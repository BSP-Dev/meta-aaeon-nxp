#!/usr/bin/env python3
"""Non-destructive filesystem R/W check on a configured block device."""
import argparse
import json
import os
import re
import signal
import stat
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

SIZE = 1024 * 1024
MIN_FREE = 16 * SIZE
FILESYSTEMS = {'ext2', 'ext3', 'ext4', 'vfat', 'exfat', 'f2fs', 'xfs'}

class TestError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code

def command(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)

def unescape(s):
    return re.sub(r'\\([0-7]{3})', lambda m: chr(int(m[1], 8)), s)

def mounts():
    result = []
    for line in Path('/proc/self/mountinfo').read_text().splitlines():
        fields, tail = line.split(' - ', 1)
        f = fields.split(); t = tail.split()
        result.append(dict(dev=f[2], root=unescape(f[3]), path=unescape(f[4]), rw='rw' in f[5].split(',') and 'rw' in t[2].split(','), fs=t[0], source=unescape(t[1])))
    return result

def candidates(device):
    # Only use the exact configured device or its direct partitions, not dm/raid/boot/RPMB.
    if not re.fullmatch(r'/dev/mmcblk\d+(?:p\d+)?', device):
        raise TestError(2, 'Expected /dev/mmcblkN or /dev/mmcblkNpN')
    try:
        if not stat.S_ISBLK(os.stat(device).st_mode): raise OSError('not a block device')
    except OSError as e:
        raise TestError(2, f'{device}: {e}') from e
    try:
        nodes=json.loads(command('lsblk','-J','--tree','-o','PATH,TYPE,FSTYPE,MAJ:MIN,RO',device))['blockdevices']
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError) as e:
        raise TestError(2, f'Cannot inspect {device}: {e}') from e
    if len(nodes)!=1 or nodes[0]['path']!=device: raise TestError(2,'Unexpected lsblk result')
    node=nodes[0]
    if node['type']=='part': return [node]
    if node['type']!='disk': raise TestError(2,'Not a disk or partition')
    parts=[p for p in node.get('children',[]) if p['type']=='part' and re.fullmatch(re.escape(device)+r'p\d+',p['path'])]
    # Do not mount a partitioned whole disk; unpartitioned filesystem is supported.
    return parts or ([node] if not node.get('children') else [])

def options(nodes, table):
    available=[]
    for n in nodes:
        if n.get('ro') not in (False,0,'0') or n.get('fstype') not in FILESYSTEMS: continue
        dev=n['maj:min']; existing=[m for m in table if m['dev']==dev or m['source']==n['path']]
        # Only test at a filesystem root, not a bind-mounted subtree or boot ESP if alternatives exist.
        for m in existing:
            if m['dev']==dev and m['rw'] and m['root']=='/' and m['fs']==n['fstype']:
                available.append((n,m['path']))
        if not existing: available.append((n,None))
    def key(pair):
        n,p=pair
        # Prefer Linux data/root filesystem over FAT boot partitions; within class reuse mount.
        return (n['fstype'] in ('vfat','exfat'),p is None,p != '/',n['path'],p or '')
    return sorted(available,key=key)

def check_mount(path, dev):
    fd=os.open(path,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    try:
        s=os.fstat(fd)
        if f'{os.major(s.st_dev)}:{os.minor(s.st_dev)}'!=dev:
            raise TestError(3, f'{path} does not belong to {dev}')
        if not any(m['path']==path and m['dev']==dev and m['root']=='/' and m['rw'] for m in mounts()):
            raise TestError(3,f'{path} is not a writable filesystem mount')
        v=os.fstatvfs(fd)
        if v.f_bavail*v.f_frsize < MIN_FREE: raise TestError(3,f'Less than 16 MiB available at {path}')
        return fd
    except BaseException:
        os.close(fd); raise

def check_io(fd):
    name='.rcd-storage-'+uuid.uuid4().hex
    created=False
    try:
        data=os.urandom(SIZE)
        try:
            filefd=os.open(name,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600,dir_fd=fd); created=True
            with os.fdopen(filefd,'wb') as f:
                f.write(data); f.flush(); os.fsync(f.fileno())
                if hasattr(os,'posix_fadvise'):
                    try: os.posix_fadvise(f.fileno(),0,0,os.POSIX_FADV_DONTNEED)
                    except OSError: pass  # cache eviction is advisory
        except OSError as e: raise TestError(4,f'Write/fsync failed: {e}') from e
        try:
            with os.fdopen(os.open(name,os.O_RDONLY|os.O_NOFOLLOW,dir_fd=fd),'rb') as f: actual=f.read(SIZE+1)
        except OSError as e: raise TestError(4,f'Read failed: {e}') from e
        if actual!=data: raise TestError(6,'Readback differs from written data')
    finally:
        if created:
            try: os.unlink(name,dir_fd=fd)
            except OSError as e: raise TestError(5,f'Cannot remove own test file {name}: {e}') from e

def test(device):
    choices=options(candidates(device),mounts())
    if not choices: raise TestError(3,f'No supported writable filesystem on {device} (read-only, unsupported or no partition)')
    errors=[]
    for node,path in choices:
        own=None; fd=None; dev=node['maj:min']; attempted_io=False
        try:
            if path is None:
                if any(m['dev']==dev or m['source']==node['path'] for m in mounts()): raise TestError(3,'Device was mounted concurrently; retry')
                own=tempfile.mkdtemp(prefix='rcd-storage-',dir='/tmp'); path=own
                # Only mount recognized filesystems and never remount/format them.
                p=subprocess.run(['mount','-t',node['fstype'],'-o','rw,nodev,nosuid,noexec',node['path'],path],capture_output=True,text=True)
                if p.returncode: raise TestError(3,f'Mount failed: {p.stderr.strip()}')
            fd=check_mount(path,dev)
            print(f"[INFO] Device: {node['path']} | Mount: {path} | Mode: {'temporary mount' if own else 'existing mount'}",flush=True)
            attempted_io=True
            check_io(fd)
            print('[INFO] 1 MiB write + fsync + readback comparison OK',flush=True)
            return
        except (TestError,OSError) as e:
            # Never hide a real I/O failure by trying another partition.
            if attempted_io: raise
            errors.append(f'{node["path"]}: {e}')
            print(f'[WARN] {errors[-1]}',flush=True)
        finally:
            if fd is not None: os.close(fd)
            if own is not None:
                # Recheck ownership; even an interrupted mount command may have mounted it.
                current=[m for m in mounts() if m['path']==own]
                if current:
                    if len(current)!=1 or current[0]['dev']!=dev: raise TestError(5,f'Unexpected mount at {own}; left untouched')
                    p=subprocess.run(['umount',own],capture_output=True,text=True)
                    if p.returncode: raise TestError(5,f'Cannot unmount own mount {own}: {p.stderr.strip()}')
                os.rmdir(own)
    raise TestError(3,'; '.join(errors) or 'No usable mount')

def main():
    p=argparse.ArgumentParser(); p.add_argument('item',choices=['EMMC','SDCARD']); p.add_argument('config'); a=p.parse_args()
    if os.geteuid()!=0: raise TestError(2,'Storage test requires root')
    try: device=json.loads(Path(a.config).read_text())['Test_items'][a.item]
    except (OSError,ValueError,KeyError,TypeError) as e: raise TestError(2,f'Invalid configuration: {e}') from e
    if not isinstance(device,str): raise TestError(2,'Invalid storage device')
    test(device)

def interrupted(signum, frame):
    raise TestError(7,'Storage test interrupted')

if __name__=='__main__':
    signal.signal(signal.SIGTERM,interrupted); signal.signal(signal.SIGINT,interrupted)
    try: main()
    except TestError as e: print(f'[ERROR] {e}',file=sys.stderr); sys.exit(e.code)
    except (OSError,ValueError,TypeError) as e: print(f'[ERROR] {e}',file=sys.stderr); sys.exit(7)
