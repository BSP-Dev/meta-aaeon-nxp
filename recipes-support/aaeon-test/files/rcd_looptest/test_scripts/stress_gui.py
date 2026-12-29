"""GTK3 stress page, displaying live machine telemetry and last run status."""
import json, time
from pathlib import Path
import rcd_stress as stress
from stress_config import settings

class Page:
    def __init__(self,window,Gtk):
        self.w=window; self.Gtk=Gtk; self.prev=None; self.last_sample=0; self.live={}
        self.page=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=7,margin=8)
        result_row=Gtk.Box(spacing=8); result_row.get_style_context().add_class('card'); self.page.pack_start(result_row,False,False,0)
        result_row.pack_start(window.label('STRESS TEST RESULT','status'),True,True,0)
        self.status=window.label('NOT RUN','result-value'); result_row.pack_end(self.status,False,False,0)
        self.result_reason=window.label('','muted'); self.result_reason.set_line_wrap(True); self.page.pack_start(self.result_reason,False,False,0)
        self.info=window.label('','muted'); self.info.set_line_wrap(True); self.page.pack_start(self.info,False,False,0)
        self.progress=Gtk.ProgressBar(show_text=True); self.page.pack_start(self.progress,False,False,0)
        row=Gtk.Box(homogeneous=True,spacing=6); self.page.pack_start(row,False,False,0); self.metrics={}
        for k,title in [('cpu','CPU LOAD'),('ram','RAM USED'),('temp','MAX TEMP'),('peak','RUN PEAK')]:
            card=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=2); card.get_style_context().add_class('card'); row.pack_start(card,True,True,0)
            card.pack_start(window.label(title,'muted'),False,False,0); val=window.label('—','metric'); card.pack_start(val,False,False,0); self.metrics[k]=val
        toolbar=Gtk.Box(spacing=6); self.page.pack_start(toolbar,False,False,0)
        toolbar.pack_start(window.label('Live hardware monitoring','status'),True,True,0)
        self.view_mode='bars'
        self.view_button=Gtk.Button(label='Show Numbers')
        self.view_button.connect('clicked',self.toggle_view); toolbar.pack_end(self.view_button,False,False,0)
        self.stack=Gtk.Stack(); self.page.pack_start(self.stack,True,True,0)
        chart_scroll=Gtk.ScrolledWindow(); self.chart_box=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=6,margin=6); chart_scroll.add(self.chart_box); self.stack.add_named(chart_scroll,'bars')
        self.chart_widgets={}
        self.store=Gtk.ListStore(str,str,str); tree=Gtk.TreeView(model=self.store)
        for i,n in enumerate(('SENSOR / CPU POLICY','READING','SOURCE / CORES')):
            c=Gtk.TreeViewColumn(n,Gtk.CellRendererText(),text=i); c.set_expand(i!=1); tree.append_column(c)
        scroll=Gtk.ScrolledWindow(); scroll.add(tree); self.stack.add_named(scroll,'numbers')
        self.stack.connect('map',lambda *_:self.apply_view())
        self.reason=window.label('','muted'); self.reason.set_line_wrap(True); self.page.pack_start(self.reason,False,False,0)
        actions=Gtk.Box(spacing=6); self.page.pack_start(actions,False,False,0)
        self.start=Gtk.Button(label='Start Stress'); self.start.get_style_context().add_class('suggested-action'); self.start.connect('clicked',self.begin)
        self.stop=Gtk.Button(label='Stop Stress'); self.stop.get_style_context().add_class('destructive-action'); self.stop.connect('clicked',lambda *_:window.command(['stop'],stress=True))
        self.cfg=Gtk.Button(label='Configuration'); self.cfg.connect('clicked',lambda *_:window.open_stress_config())
        self.log=Gtk.Button(label='Stress Log'); self.log.connect('clicked',self.show_log)
        for b in (self.start,self.stop,self.cfg,self.log): actions.pack_start(b,True,True,0)
    def apply_view(self):
        self.stack.set_visible_child_name(self.view_mode)
        self.view_button.set_label('Show Numbers' if self.view_mode=='bars' else 'Show Bars')
    def toggle_view(self,*_):
        self.view_mode='numbers' if self.view_mode=='bars' else 'bars'
        self.apply_view()
    def show_result(self,state):
        status=state.get('status','IDLE')
        styles={'PASS':'pass','FAIL':'fail','ERROR':'fail','INTERRUPTED':'interrupted','QUEUED':'running','RUNNING':'running','STOPPING':'running'}
        context=self.status.get_style_context()
        for cls in ('pass','fail','interrupted','running'):
            context.remove_class(cls)
        if status in styles: context.add_class(styles[status])
        self.status.set_text('NOT RUN' if status=='IDLE' else status)
        self.result_reason.set_text(state.get('reason') or '')
    def begin(self,*_):
        try:
            cfg=settings(json.loads(stress.control.CONFIG.read_text())); msg=f"Duration: {cfg['Duration']}s; CPU: {cfg['CPU']}; RAM: {cfg['RAM']} ({cfg['RAM_Percent']}% of available, capped); per-zone trip 0/1 thermal guard. Ensure cooling and stable power."
            _,error=stress.thermal_guard(self.live)
            if error: msg+=' '+error+'; the service will refuse to start if unresolved.'
            if cfg['RAM'] and cfg['RAM_Percent']>=90: msg+=' High RAM allocation: system responsiveness may degrade or OOM may occur.'
            if self.w.confirm('Start CPU / RAM stress?',msg): self.w.command(['start'],stress=True)
        except Exception as e: self.w.notice.set_text(str(e))
    def show_log(self,*_):
        s=stress.state(); p=Path(s['run'])/'stress.log' if s.get('run') else None
        if not p: return
        try:
            with p.open('rb') as f: f.seek(max(0,p.stat().st_size-65536)); content=f.read(65536).decode(errors='replace')
        except OSError as e: content=str(e)
        Gtk=self.Gtk; d=Gtk.Dialog(title='Stress log',transient_for=self.w,modal=True); d.set_default_size(650,360); d.add_button('Close',Gtk.ResponseType.CLOSE)
        sc=Gtk.ScrolledWindow(); view=Gtk.TextView(editable=False,monospace=True); view.get_buffer().set_text(content); sc.add(view); d.get_content_area().pack_start(sc,True,True,0); d.show_all(); d.run(); d.destroy()
    def refresh(self,ready):
        try: s=stress.state()
        except Exception as e:
            self.show_result({'status':'ERROR','reason':'Cannot read stress state: '+str(e)}); raise
        self.show_result(s); active=s['status'] in stress.ACTIVE; cfg=s.get('config') if active else settings(json.loads(stress.control.CONFIG.read_text())); cfg=cfg or {}
        if time.monotonic()-self.last_sample>=1:
            self.live,self.prev=stress.sample(self.prev); self.last_sample=time.monotonic()
        data=self.live; recorded={}
        if s.get('run'):
            try: recorded=json.loads((Path(s['run'])/'telemetry.json').read_text())
            except (OSError,ValueError): pass
        elapsed=recorded.get('elapsed',s.get('elapsed',0)) if active else s.get('elapsed',0); run_cfg=s.get('config',cfg); duration=run_cfg.get('Duration',1)
        self.info.set_text(f"Next / active settings: {'CPU ' if cfg.get('CPU') else ''}{'RAM' if cfg.get('RAM') else ''} | {cfg.get('Duration')}s | RAM {cfg.get('RAM_Percent')}% available | per-zone trip 0/1"+(f" | run allocation {s['ram_target_mib']} MiB" if 'ram_target_mib' in s else ''))
        self.progress.set_fraction(min(1,elapsed/max(1,duration))); self.progress.set_text(f'{elapsed:.0f} / {duration}s' if s.get('run') else 'Ready')
        temps=[v['celsius'] for v in data.get('temperatures',{}).values() if v.get('celsius') is not None]; peak=recorded.get('peak_temp_c',s.get('peak_temp_c'))
        for k,v,unit in [('cpu',data.get('cpu_percent'),'%'),('ram',data.get('ram_used_percent'),'%'),('temp',max(temps) if temps else None,'°C'),('peak',peak,'°C')]: self.metrics[k].set_text(f'{v:.1f}{unit}' if v is not None else 'N/A')
        rows=[]; charts=[]
        def number(v,unit='',digits=1): return f'{v:.{digits}f}{unit}' if v is not None else 'N/A'
        for key,label in [('cpu_percent','CPU loading'),('ram_used_percent','RAM used')]:
            v=data.get(key); rows.append([label,number(v,'%'),'100% scale']); charts.append((key,label,v,100,number(v,'%'),f"Available {data.get('ram_available_mib','—')} / {data.get('ram_total_mib','—')} MiB · swap used {data.get('swap_used_mib','—')} MiB" if key=='ram_used_percent' else '100% scale',False))
        for k,v in data.get('frequencies',{}).items():
            desc=f"CPU {v['cores']} / {v['source']} · max {number(v.get('max_mhz'),' MHz',0)}"
            rows.append([k,number(v['mhz'],' MHz',0),desc]); charts.append((k,k,v['mhz'],v.get('max_mhz'),number(v['mhz'],' MHz',0),desc,False))
        if not data.get('frequencies'): rows.append(['CPU frequency','N/A','cpufreq unavailable']); charts.append(('freq-na','CPU frequency',None,None,'N/A','cpufreq unavailable',False))
        unguarded=[]
        for k,v in data.get('temperatures',{}).items():
            val=v.get('celsius'); limit=v.get('limit_c'); trips=', '.join(f"T{x['index']} {x['type']} {x['celsius']:g}°C" for x in v.get('trips',[]))
            desc=f"{k} · stop {number(limit,'°C')} (T{v.get('limit_trip')})" if limit is not None else f'{k} · no valid trip 0/1'
            if trips: desc+=' · '+trips
            if val is None or limit is None: unguarded.append(k)
            label=v['type']; reading=number(val,' °C'); over=val is not None and limit is not None and val>=limit
            rows.append([label,reading,desc]); charts.append((k,label,val,limit,reading,desc,over))
        if not data.get('temperatures'): rows.append(['Thermal sensors','N/A','No thermal zones']); charts.append(('temp-na','Temperature',None,None,'N/A','No thermal zones',False))
        rows.append(['RAM available',f"{data.get('ram_available_mib','—')} MiB",f"Total {data.get('ram_total_mib','—')} MiB / swap used {data.get('swap_used_mib','—')} MiB"])
        if not hasattr(self,'last_rows') or self.last_rows!=rows:
            self.store.clear(); [self.store.append(row) for row in rows]; self.last_rows=rows
        self.update_bars(charts)
        self.reason.set_text('Per-zone guard uses lower valid T0/T1. '+('Unguarded: '+', '.join(unguarded)+'. ' if unguarded else '')+((stress.thermal_guard(data)[1] or '')+'; start blocked.' if stress.thermal_guard(data)[1] else '') )
        self.start.set_sensitive(ready and not active and stress.thermal_guard(data)[1] is None); self.stop.set_sensitive(active and not self.w.busy); self.cfg.set_sensitive(True); self.log.set_sensitive(bool(s.get('run'))); return active

    def update_bars(self,rows):
        Gtk=self.Gtk
        keys=[r[0] for r in rows]
        if list(self.chart_widgets)!=keys:
            for w in self.chart_box.get_children(): self.chart_box.remove(w)
            self.chart_widgets={}
            for key,name,*_ in rows:
                box=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=2); self.chart_box.pack_start(box,False,False,0)
                top=Gtk.Box(spacing=6); box.pack_start(top,False,False,0); label=self.w.label(name,'status'); top.pack_start(label,True,True,0); reading=self.w.label(''); top.pack_end(reading,False,False,0)
                bar=Gtk.ProgressBar(); box.pack_start(bar,False,False,0)
                desc=self.w.label('','muted'); desc.set_line_wrap(True); box.pack_start(desc,False,False,0)
                self.chart_widgets[key]=(label,reading,bar,desc)
            self.chart_box.show_all()
        for key,name,value,limit,reading,desc,over in rows:
            label,text,bar,sub=self.chart_widgets[key]; label.set_text(name); text.set_text(reading); sub.set_text(desc)
            valid=value is not None and limit is not None and limit>0
            bar.set_fraction(max(0,min(1,value/limit)) if valid else 0); bar.set_visible(valid); bar.set_no_show_all(not valid)
            style=text.get_style_context()
            if over: style.add_class('fail')
            else: style.remove_class('fail')
            bar_style=bar.get_style_context()
            if over: bar_style.add_class('fail-bar')
            else: bar_style.remove_class('fail-bar')
