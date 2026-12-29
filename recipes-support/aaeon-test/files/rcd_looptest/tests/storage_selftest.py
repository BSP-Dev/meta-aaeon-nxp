#!/usr/bin/env python3
"""Storage selection and read/write tests without mounting or touching block devices."""
import os
import stat
import json
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch, Mock
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'test_scripts'))
import storage_test as storage

def node(path,fs,dev,ro=False):
    return {'path':path,'type':'part','fstype':fs,'maj:min':dev,'ro':ro}
def mount(dev,path,fs='ext4',rw=True,root='/',source='/dev/root'):
    return {'dev':dev,'root':root,'path':path,'rw':rw,'fs':fs,'source':source}

class Tests(unittest.TestCase):
    def setUp(self):
        self.p1=node('/dev/mmcblk1p1','vfat','179:1'); self.p2=node('/dev/mmcblk1p2','ext4','179:2')
    def test_disk_tree_and_explicit_partition(self):
        disk={'path':'/dev/mmcblk1','type':'disk','children':[self.p1,self.p2,{'path':'/dev/dm-0','type':'crypt'}]}
        with patch.object(storage.os,'stat',return_value=SimpleNamespace(st_mode=stat.S_IFBLK)),patch.object(storage,'command',return_value=json.dumps({'blockdevices':[disk]})) as c:
            self.assertEqual(storage.candidates('/dev/mmcblk1'),[self.p1,self.p2]); self.assertIn('--tree',c.call_args.args)
        with patch.object(storage.os,'stat',return_value=SimpleNamespace(st_mode=stat.S_IFBLK)),patch.object(storage,'command',return_value=json.dumps({'blockdevices':[self.p2]})):
            self.assertEqual(storage.candidates('/dev/mmcblk1p2'),[self.p2])
    def test_root_mount_preferred_over_boot(self):
        table=[mount('179:1','/boot','vfat'),mount('179:2','/')]
        self.assertEqual(storage.options([self.p1,self.p2],table)[0],(self.p2,'/'))
    def test_existing_auto_mount_reuse(self):
        table=[mount('179:2','/run/media/SD Card')]
        with patch.object(storage,'candidates',return_value=[self.p2]),patch.object(storage,'mounts',return_value=table),patch.object(storage,'check_mount',return_value=88) as cm,patch.object(storage,'check_io') as io,patch.object(storage.os,'close'),patch.object(storage.subprocess,'run') as run:
            storage.test('/dev/mmcblk1'); cm.assert_called_once_with('/run/media/SD Card','179:2'); io.assert_called_once_with(88); run.assert_not_called()
    def test_readonly_and_bind_never_remounted(self):
        for table in ([mount('179:2','/',rw=False)],[mount('179:2','/bind',root='/sub')],[mount('0:5','/wrong',source=self.p2['path'])]):
            self.assertEqual(storage.options([self.p2],table),[])
        self.assertEqual(storage.options([dict(self.p2,ro=True)],[]),[])
    def test_unmounted_partition(self):
        self.assertEqual(storage.options([self.p2],[]),[(self.p2,None)])
        with tempfile.TemporaryDirectory() as tmp:
            owned=str(Path(tmp)/'owned'); os.mkdir(owned)
            table=[[],[],[mount('179:2',owned)]]
            with patch.object(storage,'candidates',return_value=[self.p2]),patch.object(storage,'mounts',side_effect=table),patch.object(storage.tempfile,'mkdtemp',return_value=owned),patch.object(storage,'check_mount',return_value=88),patch.object(storage,'check_io'),patch.object(storage.os,'close'),patch.object(storage.subprocess,'run',return_value=SimpleNamespace(returncode=0)) as run:
                storage.test('/dev/mmcblk1'); self.assertEqual(run.call_args_list[0].args[0][0],'mount'); self.assertEqual(run.call_args_list[1].args[0],['umount',owned]); self.assertFalse(Path(owned).exists())
    def test_wrong_device_never_written(self):
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaises(storage.TestError) as e: storage.check_mount(d,'999:999')
            self.assertEqual(e.exception.code,3); self.assertEqual(list(Path(d).iterdir()),[])
    def test_real_file_roundtrip_only_tmp(self):
        with tempfile.TemporaryDirectory() as d:
            keep=Path(d)/'existing.txt'; keep.write_text('untouched')
            fd=os.open(d,os.O_DIRECTORY|os.O_RDONLY)
            try: storage.check_io(fd)
            finally: os.close(fd)
            self.assertEqual(keep.read_text(),'untouched'); self.assertEqual(list(Path(d).iterdir()),[keep])
    def test_fsync_failure_cleans_owned_file(self):
        with tempfile.TemporaryDirectory() as d:
            fd=os.open(d,os.O_DIRECTORY|os.O_RDONLY)
            try:
                with patch.object(storage.os,'fsync',side_effect=OSError('mock disk failure')):
                    with self.assertRaises(storage.TestError) as e: storage.check_io(fd)
                self.assertEqual(e.exception.code,4); self.assertEqual(list(Path(d).iterdir()),[])
            finally: os.close(fd)
    def test_io_failure_does_not_retry_other_partition(self):
        table=[mount('179:1','/boot','vfat'),mount('179:2','/')]
        with patch.object(storage,'candidates',return_value=[self.p1,self.p2]),patch.object(storage,'mounts',return_value=table),patch.object(storage,'check_mount',return_value=88) as cm,patch.object(storage,'check_io',side_effect=storage.TestError(6,'bad read')),patch.object(storage.os,'close'):
            with self.assertRaises(storage.TestError) as e: storage.test('/dev/mmcblk1')
            self.assertEqual(e.exception.code,6); cm.assert_called_once_with('/','179:2')
    def test_no_fs_and_unsupported_devices(self):
        self.assertEqual(storage.options([dict(self.p2,fstype=None)],[]),[])
        with self.assertRaises(storage.TestError): storage.candidates('/dev/mmcblk1boot0')

if __name__=='__main__': unittest.main(verbosity=2)
