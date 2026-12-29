#!/usr/bin/env python3
"""GTK3 front end for the existing RCD power-cycle controller."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import rcd_control as control
from onoff_config import settings as onoff_settings

HERE = Path(__file__).resolve().parent
STATE = Path('/var/lib/rcd-powercycle/state.json')
BOOT_ID = Path('/proc/sys/kernel/random/boot_id')
CONFIG = HERE / 'defconfig.json'
CLI = HERE / 'powercycle-test.sh'


def read_state():
    try:
        data = json.loads(STATE.read_text())
    except FileNotFoundError:
        return dict(enabled=False, count=0, passed=0, failed=0, interrupted=0, last=None, options=None, target=None)
    if data.get('version') != 1:
        raise ValueError('Unsupported controller state version')
    return data


def manual_selection(data, scripts, previous_order=None, previous_selected=None):
    """Order is authoritative for defaults, not a filter for optional tests."""
    order = data['Order']
    if (not isinstance(order, list) or not all(isinstance(n, str) and re.fullmatch(r'[A-Za-z0-9_]+', n) for n in order)
            or len(set(order)) != len(order)):
        raise ValueError('Invalid or duplicate names in config Order')
    available = set(scripts) & set(data['Test_items'])
    names = list(order) + [n for n in scripts if n not in order and n in available]
    selected = set(order) if previous_selected is None or order != previous_order else set(previous_selected)
    return names, available, selected & available, list(order)


def start_args(mode, cycles, settle, delay, timeout, items, stop_on_fail):
    if not items:
        raise ValueError('Select at least one available I/O test in Settings.')
    args = ['start', '--mode', mode, '--config', str(CONFIG), '--settle', str(settle), '--delay', str(delay), '--timeout', str(timeout), '--items', ','.join(items)]
    if cycles:
        args += ['--cycles', str(cycles)]
    if stop_on_fail:
        args += ['--stop-on-fail']
    return args


def item_rows(state, selected):
    last = state.get('last') or {}
    opts = state.get('options') or {}
    names = opts.get('items', selected) if last or state.get('enabled') else selected
    results = last.get('items', {})
    for name in names:
        r = results.get(name)
        if r:
            yield name, r['result'], str(r.get('exit_code', '-'))
        elif last.get('result') == 'RUNNING' and last.get('current_item') == name:
            yield name, 'RUNNING', '-'
        elif last.get('result') == 'INTERRUPTED':
            yield name, 'NOT COMPLETED', '-'
        elif last.get('result') in ('FAIL', 'PASS'):
            yield name, 'NOT RUN', '-'
        else:
            yield name, 'PENDING', '-'


def main():
    if os.geteuid() != 0:
        print('Run powercycle-gui.sh with sudo to access the test controller.', file=sys.stderr)
        return 1
    try:
        import gi
        gi.require_version('Gtk', '3.0')
        from gi.repository import Gtk, Gdk, GLib
    except (ImportError, ValueError) as e:
        print('GTK3/PyGObject unavailable: ' + str(e), file=sys.stderr)
        return 1
    if not Gtk.init_check()[0]:
        print('Cannot connect to the desktop display. Check the active session and display environment.', file=sys.stderr)
        return 1

    class Window(Gtk.Window):
        def __init__(self):
            super().__init__(title='RCD Factory Test V1.0')
            self.set_default_size(840, 510)
            self.set_border_width(12)
            self.busy = False
            self.dead = False
            self.state = None
            self.last_rows = None
            self.config_error = ''
            self.connect('destroy', self.close)
            css = Gtk.CssProvider()
            css.load_from_data(b'''window {background: #eef2f6; color: #172536;} .headline {font-size: 22px; font-weight: bold;} .metric {font-size: 26px; font-weight: bold;} .muted {color: #546679;} .pass {color: #157343;} .fail {color: #b42318;} .card {background: #ffffff; border: 1px solid #d5dee8; border-radius: 6px; padding: 8px;} button {min-height: 34px;} .status {font-weight: bold;} .result-value {font-size: 28px; font-weight: bold;} .interrupted {color: #a15c00;} .running {color: #1766b2;} .fail-bar progress {background-color: #b42318;} progressbar trough {min-height: 10px;} progressbar progress {min-height: 10px;}''')
            Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
            root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
            self.add(root)
            head = Gtk.Box(spacing=8)
            root.pack_start(head, False, False, 0)
            head.pack_start(self.label('RCD Factory Test V1.0', 'headline'), True, True, 0)
            self.badge = self.label('STOPPED', 'status')
            head.pack_end(self.badge, False, False, 0)
            self.power_header = Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=6)
            root.pack_start(self.power_header, False, False, 0)
            metrics = Gtk.Box(homogeneous=True, spacing=6)
            self.power_header.pack_start(metrics, False, False, 0)
            self.metrics = {}
            for title, key, style in [('BOOT COUNT','count',''), ('PASS','passed','pass'), ('FAIL','failed','fail'), ('INTERRUPTED','interrupted','')]:
                card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
                card.get_style_context().add_class('card')
                card.pack_start(self.label(title,'muted'), False, False, 0)
                val = self.label('0', 'metric')
                if style: val.get_style_context().add_class(style)
                self.metrics[key] = val
                card.pack_start(val, False, False, 0)
                metrics.pack_start(card, True, True, 0)
            self.progress = Gtk.ProgressBar(show_text=True)
            self.power_header.pack_start(self.progress, False, False, 0)
            self.detail = self.label('No test started', 'muted')
            self.detail.set_line_wrap(True)
            self.power_header.pack_start(self.detail, False, False, 0)
            self.tabs = Gtk.Notebook()
            root.pack_start(self.tabs, True, True, 0)
            self.store = Gtk.ListStore(str, str, str, str)
            self.tree = Gtk.TreeView(model=self.store)
            for i, title in enumerate(['I/O TEST', 'RESULT', 'EXIT CODE']):
                renderer = Gtk.CellRendererText()
                col = Gtk.TreeViewColumn(title, renderer, text=i, **({'foreground':3} if i == 1 else {}))
                col.set_expand(i < 2)
                self.tree.append_column(col)
            self.tree.connect('row-activated', self.show_log)
            scroll = Gtk.ScrolledWindow(); scroll.add(self.tree)
            self.onoff_page=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=7,margin=8)
            self.onoff_page.pack_start(scroll,True,True,0)
            self.tabs.append_page(self.onoff_page, Gtk.Label(label='OnOff Test'))
            self.build_manual()
            self.build_config()
            import stress_gui
            self.stress_page=stress_gui.Page(self,Gtk)
            self.tabs.append_page(self.stress_page.page,Gtk.Label(label='Stress Test'))
            self.tabs.reorder_child(self.onoff_page,0)
            self.tabs.reorder_child(self.manual_page,1)
            self.tabs.reorder_child(self.stress_page.page,2)
            self.tabs.set_current_page(0)
            self.tabs.set_scrollable(True)
            import history_gui
            self.history_page = history_gui.build(self, Gtk, GLib)
            self.tabs.append_page(self.history_page, Gtk.Label(label="History"))
            self.notice = self.label('', 'muted'); self.notice.set_line_wrap(True)
            root.pack_start(self.notice, False, False, 0)
            buttons = Gtk.Box(spacing=8)
            self.onoff_page.pack_end(buttons, False, False, 0)
            self.start = Gtk.Button(label='Start OnOff'); self.start.get_style_context().add_class('suggested-action'); self.start.connect('clicked',self.start_clicked)
            self.stop = Gtk.Button(label='Stop OnOff'); self.stop.get_style_context().add_class('destructive-action'); self.stop.connect('clicked',lambda *_: self.command(['stop']))
            refresh = Gtk.Button(label='Refresh'); refresh.connect('clicked',lambda *_: self.refresh())
            self.reset = Gtk.Button(label='Reset Counters'); self.reset.connect('clicked',self.reset_clicked); buttons.pack_start(self.reset,False,False,0)
            buttons.pack_start(self.start, True, True, 0); buttons.pack_start(self.stop, True, True, 0); buttons.pack_end(refresh,False,False,0)
            self.onoff_cfg=Gtk.Button(label='Configuration'); self.onoff_cfg.set_tooltip_text('Open OnOff Settings'); self.onoff_cfg.connect('clicked',lambda *_:self.open_config('onoff')); buttons.pack_start(self.onoff_cfg,False,False,0)
            self.tabs.connect('switch-page',self.switch_page)
            self.refresh()
            GLib.timeout_add(1000,self.refresh)

        def label(self, value, style=None):
            l = Gtk.Label(label=value, xalign=0)
            if style: l.get_style_context().add_class(style)
            return l

        def switch_page(self,notebook,page,index):
            if page is self.history_page or index==self.tabs.page_num(self.history_page):
                self.history_page.reload()
            power_page=index==self.tabs.page_num(self.onoff_page)
            for w in (self.power_header,self.badge):
                w.set_visible(power_page)
            # show_all() during initialization must not reveal power-only controls on other tabs.
                w.set_no_show_all(not power_page)

        def build_manual(self):
            page=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=7,margin=8)
            self.manual_page=page
            self.tabs.append_page(page,Gtk.Label(label='I/O & Loop Test'))
            self.manual_label=self.label('IDLE','status'); page.pack_start(self.manual_label,False,False,0)
            self.manual_progress=Gtk.ProgressBar(show_text=True); page.pack_start(self.manual_progress,False,False,0)
            metrics=Gtk.Box(homogeneous=True,spacing=6); page.pack_start(metrics,False,False,0)
            self.manual_metrics={}
            for title,key,style in [('LOOPS DONE','completed_loops',''),('PASS LOOPS','passed_loops','pass'),('FAIL LOOPS','failed_loops','fail')]:
                card=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=2); card.get_style_context().add_class('card')
                card.pack_start(self.label(title,'muted'),False,False,0); value=self.label('0','metric')
                if style: value.get_style_context().add_class(style)
                card.pack_start(value,False,False,0); metrics.pack_start(card,True,True,0); self.manual_metrics[key]=value
            tools=Gtk.Box(spacing=6); page.pack_start(tools,False,False,0)
            self.select_all=Gtk.Button(label='All'); self.select_all.connect('clicked',lambda *_:self.select_manual(True)); tools.pack_start(self.select_all,False,False,0)
            self.select_none=Gtk.Button(label='Clear'); self.select_none.connect('clicked',lambda *_:self.select_manual(False)); tools.pack_start(self.select_none,False,False,0)
            self.select_defaults=Gtk.Button(label='Defaults'); self.select_defaults.set_tooltip_text('Restore defconfig.json Order selection'); self.select_defaults.connect('clicked',self.restore_manual_defaults); tools.pack_start(self.select_defaults,False,False,0)
            self.manual_loops=Gtk.SpinButton.new_with_range(0,1000000,1); self.manual_loops.set_value(1)
            self.manual_timeout=Gtk.SpinButton.new_with_range(1,86400,1); self.manual_timeout.set_value(300)
            tools.pack_start(self.label('Loops (0=∞)'),False,False,0); tools.pack_start(self.manual_loops,False,False,0)
            tools.pack_start(self.label('Timeout/item (s)'),False,False,0); tools.pack_start(self.manual_timeout,False,False,0)
            # Selection and results share a single table. The store is updated in place.
            self.manual_store=Gtk.ListStore(bool,str,str,str,str,str,str,str,str,bool)
            self.manual_tree=Gtk.TreeView(model=self.manual_store)
            self.manual_tree.set_tooltip_text('Run selects the next test. Results show the latest run. Double-click a row for logs.')
            toggle=Gtk.CellRendererToggle(); self.manual_toggle=toggle
            toggle.connect('toggled',self.toggle_manual)
            self.manual_tree.append_column(Gtk.TreeViewColumn('Run',toggle,active=0,sensitive=9))
            for i,title in enumerate(['I/O','Current','PASS','FAIL','Last loop','Last result','RC'],1):
                renderer=Gtk.CellRendererText()
                col=Gtk.TreeViewColumn(title,renderer,text=i,**({'foreground':8} if i==2 else {})); col.set_expand(i in (1,2)); self.manual_tree.append_column(col)
            self.manual_tree.connect('row-activated',lambda *_:self.manual_item_log())
            sc=Gtk.ScrolledWindow(); sc.set_min_content_height(125); sc.add(self.manual_tree); page.pack_start(sc,True,True,0)
            self.manual_selected=None; self.manual_order=None; self.manual_names=[]; self.manual_available=set(); self.manual_ready=False; self.manual_display_key=None
            self.rebuild_manual_checks()
            actions=Gtk.Box(spacing=6); page.pack_end(actions,False,False,0)
            self.single=Gtk.Button(label='Run Single'); self.single.connect('clicked',lambda *_:self.manual_start(True))
            self.loop_run=Gtk.Button(label='Run Looptest'); self.loop_run.get_style_context().add_class('suggested-action'); self.loop_run.connect('clicked',lambda *_:self.manual_start(False))
            self.manual_stop=Gtk.Button(label='Stop I/O'); self.manual_stop.get_style_context().add_class('destructive-action'); self.manual_stop.connect('clicked',lambda *_:self.manual_command(['stop']))
            self.detail_log=Gtk.Button(label='Details / Log'); self.detail_log.connect('clicked',self.manual_item_log)
            io_cfg=Gtk.Button(label="Configuration"); io_cfg.connect("clicked",self.open_io_config)
            for b in (self.single,self.loop_run,self.manual_stop,self.detail_log,io_cfg): actions.pack_start(b,True,True,0)

        def rebuild_manual_checks(self):
            try:
                d=json.loads(CONFIG.read_text())
                self.manual_names,self.manual_available,self.manual_selected,self.manual_order=manual_selection(d,control.scripts(),self.manual_order,self.manual_selected)
            except Exception as e:
                self.manual_names=[]; self.manual_available=set(); self.manual_selected=set(); self.manual_order=None; self.manual_label.set_text(str(e))
            self.manual_display_key=None

        def restore_manual_defaults(self,*_):
            if self.manual_ready:
                self.manual_selected=None
                self.rebuild_manual_checks(); self.refresh()

        def select_manual(self,all_items):
            if self.manual_ready:
                self.manual_selected=set(self.manual_names)&self.manual_available if all_items else set()
                self.refresh()

        def toggle_manual(self,renderer,path):
            row=self.manual_store[path]; name=row[1]
            if not self.manual_ready or name not in self.manual_available: return
            if name in self.manual_selected: self.manual_selected.remove(name)
            else: self.manual_selected.add(name)
            self.refresh()

        def build_config(self):
            import config_gui
            self.config_editor=config_gui.Editor(Gtk,control,lambda msg:self.notice.set_text(msg),self.config_saved)
            self.tabs.append_page(self.config_editor.page,Gtk.Label(label='Configuration'))

        def config_saved(self,reset_selection=False):
            if reset_selection:
                self.manual_selected=None
            self.rebuild_manual_checks(); self.refresh()

        def open_config(self,category):
            self.tabs.set_current_page(self.tabs.page_num(self.config_editor.page))
            self.config_editor.menu.set_active_id(category)

        def open_stress_config(self):
            self.open_config('stress')

        def open_io_config(self,*_):
            model,it=self.manual_tree.get_selection().get_selected()
            name=model[it][1] if it is not None else None
            category=self.config_editor.io_category(name)
            self.open_config(category)

        def confirm(self,title,message):
            d=Gtk.MessageDialog(transient_for=self,modal=True,message_type=Gtk.MessageType.WARNING,buttons=Gtk.ButtonsType.OK_CANCEL,text=title); d.format_secondary_text(message); r=d.run(); d.destroy(); return r==Gtk.ResponseType.OK

        def reset_clicked(self,*_):
            if self.confirm('Reset power-cycle counters?','All power counters become zero. Previous state and logs are archived. Manual results are not reset.'):
                self.command(['reset'])

        def manual_start(self,single):
            selected=[n for n in self.manual_names if n in self.manual_selected and n in self.manual_available]
            if not selected or (single and len(selected)!=1): self.notice.set_text('Select exactly one item for Run Single.' if single else 'Select at least one item.'); return
            if not self.confirm('Start peripheral test?','Check storage device paths, USB media, network and loopback fixtures. eMMC/SD write a temporary file; RTC temporarily writes the hardware clock; LAN may change network settings.'): return
            self.manual_command(['start','--items',','.join(selected),'--loops',str(1 if single else self.manual_loops.get_value_as_int()),'--timeout',str(self.manual_timeout.get_value_as_int())])

        def manual_command(self,args): self.command(args,manual=True)

        def manual_item_log(self,*_):
            m=control.manual_state()
            if not m.get('run'): return
            run=Path(m['run']); active=m.get('status') in ('RUNNING','STOPPING')
            base=run/'item-logs'
            if active:
                try:
                    with (HERE/'output'/'LoopTest.txt').open() as f: prefix=f.read(4096)
                    if f"Config: {run}/config.json" in prefix: base=HERE/'output'/'console'
                except OSError: pass
            d=Gtk.Dialog(title='I/O test details',transient_for=self,modal=True); d.set_default_size(680,400); d.add_button('Close',Gtk.ResponseType.CLOSE)
            box=d.get_content_area(); combo=Gtk.ComboBoxText(); box.pack_start(combo,False,False,0)
            view=Gtk.TextView(editable=False,monospace=True); sc=Gtk.ScrolledWindow(); sc.add(view); box.pack_start(sc,True,True,0)
            paths=sorted(base.glob('*.log'),key=lambda p:p.name,reverse=True)
            model,selected=self.manual_tree.get_selection().get_selected(); preferred=None
            if selected is not None:
                name=model[selected][1]; progress=control.manual_progress(m); r=progress.get('items',{}).get(name,{})
                number=progress.get('current_loop') if r.get('status')=='RUNNING' else r.get('last_loop')
                if number: preferred=str(base/f'{number}_{name}.log')
            combo.append(str(run/'console.log'),'Full run console')
            for p in paths: combo.append(str(p),p.name)
            def changed(*_):
                p=combo.get_active_id()
                if p:
                    try:
                        with Path(p).open('rb') as f:
                            f.seek(max(0,os.fstat(f.fileno()).st_size-65536)); view.get_buffer().set_text(f.read(65536).decode(errors='replace'))
                    except OSError as e: view.get_buffer().set_text(str(e))
            combo.connect('changed',changed)
            if not preferred or not combo.set_active_id(preferred): combo.set_active(0)
            d.show_all(); d.run(); d.destroy()

        def refresh_manual(self,enabled,stress_active=False):
            m=control.manual_state(); status=m.get('status','IDLE'); active=status in ('QUEUED','RUNNING','STOPPING')
            progress=control.manual_progress(m); items=progress.get('items',{}); run_names=m.get('items',[])
            target=m.get('loops',0); current=progress.get('current_loop',0); done=progress.get('completed_loops',0)
            current_item=progress.get('current_item')
            self.manual_label.set_text(f"{status}  |  Loop {current or '—'} / {target or '∞'}" + (f"  |  Testing: {current_item}" if current_item else '') + ('  |  Previous-version result (details only)' if m.get('run') and not progress and not active else ''))
            total_items=sum(r.get('passed',0)+r.get('failed',0) for r in items.values())
            self.manual_progress.set_fraction(min(1.0,total_items/(target*len(run_names))) if target and run_names else 0)
            self.manual_progress.set_text('Legacy result — open Details / Log' if m.get('run') and not progress and not active else f'{done} / {target if target else "∞"} loops completed  •  {total_items} item checks' if m.get('run') else 'Ready — select items and start')
            for key,value in self.manual_metrics.items(): value.set_text(str(progress.get(key,0)) if progress or not m.get('run') or active else '—')
            ready=not self.busy and not enabled and not active and not stress_active; self.manual_ready=ready
            names=self.manual_names+[n for n in run_names if n not in self.manual_names]
            rows=[]
            for name in names:
                r=items.get(name,{}); res=r.get('status','PENDING' if active and name in run_names else '—')
                if name in run_names and not r and not active and m.get('run'): res='NO DATA'
                if name in run_names and not r and active: res='PENDING'
                if not active and res=='PENDING' and status in ('INTERRUPTED','ERROR'): res='NOT RUN'
                checked=name in (run_names if active else self.manual_selected)
                has_data=bool(r) or (active and name in run_names)
                color={'PASS':'#157343','FAIL':'#b42318','RUNNING':'#1766b2','INTERRUPTED':'#a15c00','ERROR':'#b42318','TIMEOUT':'#b42318'}.get(res,'#546679')
                rows.append([checked,name,res,str(r.get('passed',0)) if has_data else '—',str(r.get('failed',0)) if has_data else '—',str(r.get('last_loop') or '—'),r.get('last_result') or '—',str(r['exit_code']) if r.get('exit_code') is not None else '—',color,ready and name in self.manual_available])
            # Preserve the selected row and scroll position across polling updates.
            if rows!=self.manual_display_key:
                if len(self.manual_store)==len(rows) and all(row[1]==new[1] for row,new in zip(self.manual_store,rows)):
                    for row,new in zip(self.manual_store,rows):
                        for i,v in enumerate(new):
                            if row[i]!=v: row[i]=v
                else:
                    self.manual_store.clear()
                    for row in rows: self.manual_store.append(row)
                self.manual_display_key=rows
            self.manual_toggle.set_property('activatable',ready)
            for w in (self.select_all,self.select_none,self.select_defaults,self.manual_loops,self.manual_timeout): w.set_sensitive(ready)
            self.config_editor.set_sensitive(ready)
            selected=self.manual_selected & self.manual_available
            self.single.set_sensitive(ready and len(selected)==1); self.loop_run.set_sensitive(ready and bool(selected))
            self.manual_stop.set_sensitive(not self.busy and active); self.detail_log.set_sensitive(bool(m.get('run')))
            self.reset.set_sensitive(ready); return active

        def selected(self):
            try: return onoff_settings(json.loads(CONFIG.read_text()))["Items"]
            except Exception: return []

        def refresh(self):
            if self.dead: return False
            try:
                s = read_state(); self.state = s
                last = s.get('last') or {}; o = s.get('options') or {}; enabled = s['enabled']
                same_boot = last.get('boot_id') == BOOT_ID.read_text().strip()
                action = last.get('action','NONE'); result = last.get('result','-')
                badge = ('ARMED / NEXT BOOT' if enabled and (not same_boot or (action == 'STOPPED' and result != 'RUNNING')) else 'RUNNING' if enabled and result == 'RUNNING' else 'SHUTDOWN PENDING' if enabled and action == 'WAITING' else 'ENABLED' if enabled else 'STOPPED')
                self.badge.set_text(badge)
                for k,v in self.metrics.items(): v.set_text(str(s.get(k,0)))
                target = s.get('target'); count = s.get('count',0)
                self.progress.set_fraction(min(1.0,count/target) if target else 0)
                self.progress.set_text(f'{count} / {target}' if target else f'{count} / Unlimited (cumulative)')
                self.detail.set_text(f"Mode: {o.get('mode','-').upper()}  |  Last: {result}  |  Action: {action}" + (f"\n{last['reason']}" if last.get('reason') else '') + (f"\nCurrent I/O: {last['current_item']}" if result == 'RUNNING' and last.get('current_item') else ''))
                if not enabled:
                    try:
                        next_cfg=onoff_settings(json.loads(CONFIG.read_text()))
                        self.detail.set_text(self.detail.get_text()+f"\nNext saved settings: {next_cfg['Mode']} · {next_cfg['Cycles'] or 'unlimited'} cycles · {len(next_cfg['Items'])} I/O")
                    except Exception as e: self.detail.set_text(self.detail.get_text()+'\nConfiguration: '+str(e))
                rows = list(item_rows(s,self.selected()))
                if rows != self.last_rows:
                    self.store.clear()
                    for name,res,rc in rows: self.store.append([name,res,rc,{'PASS':'#157343','FAIL':'#b42318','RUNNING':'#1766b2'}.get(res,'#546679')])
                    self.last_rows = rows
                import rcd_stress
                stress_active=rcd_stress.state()["status"] in rcd_stress.ACTIVE
                manual_active=self.refresh_manual(enabled,stress_active)
                try: self.stress_page.refresh(not self.busy and not enabled and not manual_active)
                except Exception as e: self.stress_page.reason.set_text("Telemetry/config error: "+str(e)); self.stress_page.start.set_sensitive(False); self.stress_page.stop.set_sensitive(stress_active and not self.busy)
                self.start.set_sensitive(not self.busy and not enabled and not manual_active and not stress_active and not self.config_error)
                self.stop.set_sensitive(not self.busy and (enabled or result == 'RUNNING'))
            except Exception as e:
                self.badge.set_text('STATE ERROR'); self.detail.set_text(str(e)); self.start.set_sensitive(False); self.stop.set_sensitive(not self.busy); self.single.set_sensitive(False); self.loop_run.set_sensitive(False); self.manual_ready=False; self.manual_toggle.set_property('activatable',False); self.stress_page.start.set_sensitive(False); self.config_editor.set_sensitive(False)
            return True

        def start_clicked(self,*_):
            try:
                cfg=onoff_settings(control.validate(json.loads(CONFIG.read_text())))
                args = start_args(cfg['Mode'],cfg['Cycles'],cfg['Boot_Settle'],cfg['Shutdown_Delay'],cfg['Timeout'],cfg['Items'],cfg['Stop_On_Fail'])
                s = read_state(); last = s.get('last') or {}
                extra = '\nThis boot was already counted. Manually reboot or power cycle after arming.' if last.get('boot_id') == BOOT_ID.read_text().strip() else ''
                if cfg['Mode'] == 'poweroff': extra += '\nExternal hardware must restore power after shutdown.'
                msg = Gtk.MessageDialog(transient_for=self,modal=True,message_type=Gtk.MessageType.WARNING,buttons=Gtk.ButtonsType.OK_CANCEL,text='Start automated power-cycle testing?')
                msg.format_secondary_text('The device may automatically shut down or reboot. Review storage device paths, USB media and fixtures first. RTC temporarily writes the hardware clock and LAN may change network settings.'+f"\nSaved settings: {cfg['Mode']}, {cfg['Cycles'] or 'unlimited'} additional cycles; {', '.join(cfg['Items'])}."+extra)
                answer = msg.run(); msg.destroy()
                if answer == Gtk.ResponseType.OK: self.command(args)
            except Exception as e: self.notice.set_text(str(e))

        def command(self,args,manual=False,stress=False):
            if self.busy: return
            self.busy=True; self.notice.set_text('Executing '+args[0]+' ...'); self.refresh()
            def worker():
                try:
                    p = subprocess.run(([sys.executable,str(HERE/'rcd_stress.py')] if stress else [sys.executable,str(HERE/'rcd_control.py')] if manual else ['/bin/bash',str(CLI)])+args,cwd=HERE,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
                    message = ('Command completed.' if p.returncode == 0 else 'ERROR: '+p.stdout.strip())
                    if p.returncode == 0 and args[0] == 'start' and not manual and not stress:
                        message = 'Test armed. If this boot was already counted, restart manually.'
                    elif p.returncode == 0 and args[0] == 'stop' and not manual and not stress: message = 'Test stopped. Counters and logs retained; a submitted shutdown cannot be undone.'
                except Exception as e: message = 'ERROR: '+str(e)
                GLib.idle_add(self.command_done,message)
            threading.Thread(target=worker,daemon=False).start()

        def command_done(self,message):
            if self.dead: return False
            self.busy=False; self.notice.set_text(message); self.refresh(); return False

        def show_log(self,tree,path,col):
            last = (self.state or {}).get('last') or {}
            if not last: return
            name = self.store[path][0]
            log = STATE.parent/'logs'/f"cycle_{last['number']:06d}"/(name+'.log')
            try:
                with log.open('rb') as f:
                    f.seek(max(0,log.stat().st_size-65536)); content=f.read(65536).decode(errors='replace')
            except OSError as e: content=str(e)
            d=Gtk.Dialog(title=f'Cycle {last["number"]}: {name}',transient_for=self,modal=True); d.set_default_size(650,360); d.add_button('Close',Gtk.ResponseType.CLOSE)
            text=Gtk.TextView(editable=False,monospace=True); text.get_buffer().set_text(content)
            sc=Gtk.ScrolledWindow(); sc.add(text); d.get_content_area().pack_start(sc,True,True,0); d.show_all(); d.run(); d.destroy()

        def close(self,*_):
            self.dead=True; Gtk.main_quit()

    window=Window(); window.show_all(); window.tabs.set_current_page(window.tabs.page_num(window.onoff_page)); window.switch_page(window.tabs,None,window.tabs.get_current_page()); Gtk.main(); return 0


if __name__ == '__main__':
    sys.exit(main())
