"""Typed GTK3 configuration editor. All edits are applied to a draft, not disk."""
import copy, json, glob, re
from pathlib import Path
from stress_config import DEFAULTS, RAM_OPTIONS, UNITS, duration_display
from onoff_config import DEFAULTS as ONOFF_DEFAULTS

LABELS={'Duration':'Test duration','RAM_Percent':'RAM allocation (% of available)','CPU_Workers':'CPU workers (0 = all)','Sample_Interval':'Telemetry interval (seconds)','U2':'USB 2.0 device count','U3':'USB 3.0 device count','speed_u2':'USB 2.0 minimum speed (MB/s)','speed_u3':'USB 3.0 minimum speed (MB/s)','support_f81439':'F81439 mode switching','EEPROM':'EEPROM command (legacy report)'}
RANGES={'Duration':(5,604800),'CPU_Workers':(0,256),'Sample_Interval':(1,5),'U2':(0,128),'U3':(0,128),'LAN':(0,64),'RTC':(0,63),'Time':(0,604800)}

LABELS.update(Mode='Power mode',Cycles='Additional cycles (0 = unlimited)',Boot_Settle='Boot settle (s)',Shutdown_Delay='Shutdown delay (s)',Timeout='Timeout per item (s)',Stop_On_Fail='Stop after any failed cycle')
RANGES.update(Cycles=(0,1000000),Boot_Settle=(0,3600),Shutdown_Delay=(0,3600),Timeout=(1,86400))

class Editor:
    def __init__(self,Gtk,control,notice,on_save):
        self.Gtk=Gtk; self.control=control; self.notice=notice; self.on_save=on_save; self.draft={}; self.categories={}; self.original=None; self.dirty=False
        self.page=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=8,margin=8)
        profile_bar=Gtk.Box(spacing=8); self.page.pack_start(profile_bar,False,False,0)
        self.active_profile=Gtk.Label(label='Active configuration: not loaded',xalign=0); self.active_profile.set_line_wrap(True)
        profile_bar.pack_start(self.active_profile,True,True,0)
        self.load_button=Gtk.Button(label='Load Profile…'); self.load_button.set_tooltip_text('Select a JSON file and make it the persistent active defconfig.json'); self.load_button.connect('clicked',self.load_profile); profile_bar.pack_end(self.load_button,False,False,0)
        bar=Gtk.Box(spacing=8); self.page.pack_start(bar,False,False,0)
        bar.pack_start(Gtk.Label(label='Settings category'),False,False,0)
        self.menu=Gtk.ComboBoxText(); bar.pack_start(self.menu,True,True,0); self.menu.connect('changed',lambda *_:self.render())
        for key,title in [('io','I/O'),('stress','Stress'),('onoff','OnOff')]:
            b=Gtk.Button(label=title); b.connect('clicked',lambda _,k=key:self.menu.set_active_id(self.io_category() if k=='io' else k)); bar.pack_start(b,False,False,0)
        self.status=Gtk.Label(xalign=0); self.status.set_line_wrap(True); self.page.pack_start(self.status,False,False,0)
        self.sc=Gtk.ScrolledWindow(); self.page.pack_start(self.sc,True,True,0)
        self.form=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=8,margin=8); self.sc.add(self.form)
        actions=Gtk.Box(spacing=6); self.page.pack_start(actions,False,False,0)
        self.reload_button=Gtk.Button(label='Reload'); self.reload_button.connect('clicked',lambda *_:self.reload(True))
        self.validate_button=Gtk.Button(label='Validate'); self.validate_button.connect('clicked',lambda *_:self.save(False))
        self.save_button=Gtk.Button(label='Save Configuration'); self.save_button.get_style_context().add_class('suggested-action'); self.save_button.connect('clicked',lambda *_:self.save(True))
        for b in (self.reload_button,self.validate_button,self.save_button): actions.pack_start(b,True,True,0)
        self.reload()
    def reload(self,confirm=False):
        Gtk=self.Gtk
        if confirm and self.dirty:
            d=Gtk.MessageDialog(modal=True,buttons=Gtk.ButtonsType.OK_CANCEL,text='Discard unsaved changes?'); result=d.run(); d.destroy()
            if result!=Gtk.ResponseType.OK: return
        try:
            self.original=None
            raw=self.control.CONFIG.read_text(); self.original=raw; data=json.loads(raw)
            if not isinstance(data,dict) or not isinstance(data.get('Test_items'),dict): raise ValueError('Invalid configuration object')
            self.draft=data; self.draft['Stress']={**DEFAULTS,**data.get('Stress',{})}; self.draft['Stress'].pop('Thermal_Limit_C',None)
            self.draft['OnOff']={**ONOFF_DEFAULTS,'Items':[n for n in data['Order'] if n not in ('CPU','RAM')] or list(data['Order']),**data.get('OnOff',{})}; self.dirty=False
            self.rebuild_menu(); self.active_profile.set_text('Active: '+str(data.get('Machine','Unknown machine'))+' | defconfig.json'); self.status.set_text('Loaded defconfig.json — changes are not applied until Save.')
            if confirm: self.on_save()
        except Exception as e:
            self.active_profile.set_text('Active configuration: unavailable')
            self.status.set_text('Cannot load configuration: '+str(e))
    def load_profile(self,*_):
        Gtk=self.Gtk
        parent=self.page.get_toplevel()
        chooser=Gtk.FileChooserDialog(title='Load configuration profile',transient_for=parent,action=Gtk.FileChooserAction.OPEN)
        chooser.add_buttons('Cancel',Gtk.ResponseType.CANCEL,'Open',Gtk.ResponseType.OK)
        chooser.set_current_folder(str(self.control.CONFIG.parent))
        filter_json=Gtk.FileFilter(); filter_json.set_name('JSON configuration (*.json)'); filter_json.add_pattern('*.json'); filter_json.add_pattern('*.JSON'); chooser.add_filter(filter_json)
        try:
            path=chooser.get_filename() if chooser.run()==Gtk.ResponseType.OK else None
        finally:
            chooser.destroy()
        if not path: return
        try:
            # Read once; the exact reviewed contents are what will be committed.
            raw,data=self.control.read_profile(Path(path))
            warning=('\nWARNING: Factory DB or Flash is enabled in this profile. Review before running legacy factory scripts.' if any(isinstance(data.get(k),dict) and data[k].get('Option')=='y' for k in ('DB','Flash')) else '')
            message=(f"File: {Path(path).name}\nMachine: {data['Machine']}\nOrder: {', '.join(data['Order'])}"
                     '\n\nReplace the active defconfig.json? The current file is backed up; the source profile is not modified. '
                     'The selection persists after reboot. Existing counters and logs remain; reset OnOff counters separately if changing boards.'
                     +('\nUnsaved editor changes will be discarded.' if self.dirty else '')+warning)
            dialog=Gtk.MessageDialog(transient_for=parent,modal=True,message_type=Gtk.MessageType.WARNING,buttons=Gtk.ButtonsType.OK_CANCEL,text='Activate this profile?')
            dialog.format_secondary_text(message)
            try: confirmed=dialog.run()==Gtk.ResponseType.OK
            finally: dialog.destroy()
            if not confirmed: return
            self.apply_profile(raw)
            self.notice('Profile activated: '+Path(path).name+' — saved as defconfig.json.')
        except Exception as e:
            self.notice('Cannot activate profile: '+str(e))
    def apply_profile(self,raw):
        self.control.save_config(raw,expected=self.original)
        self.reload()
        # A deliberate profile switch resets temporary I/O checkboxes, even if Order is identical.
        self.on_save(reset_selection=True)
    def rebuild_menu(self):
        selected=self.menu.get_active_id(); self.menu.remove_all()
        self.categories={'general':('General / Machine',[(k,) for k in self.draft if k not in ('Order','Test_items','Stress','OnOff','DB','Flash')]),'stress':('Stress Test',[('Stress',)]),'onoff':('OnOff Settings',[('OnOff',)])}
        for k in ('DB','Flash'):
            if k in self.draft: self.categories[k]=(k+' (legacy factory)',[(k,)])
        for k in self.draft['Test_items']: self.categories['item:'+k]=(k,[('Test_items',k)])
        for k,(label,_) in self.categories.items(): self.menu.append(k,label)
        if not selected or not self.menu.set_active_id(selected): self.menu.set_active(0)
        self.render()
    def io_category(self,name=None):
        """Open a real I/O category; Order is retained on disk but not editable here."""
        if name and 'item:'+name in self.categories:
            return 'item:'+name
        current=self.menu.get_active_id()
        if current and current.startswith('item:') and current in self.categories:
            return current
        for item in self.draft.get('Order',[]):
            if 'item:'+item in self.categories:
                return 'item:'+item
        return next((key for key in self.categories if key.startswith('item:')),'general')
    def get(self,path):
        v=self.draft
        for k in path: v=v[k]
        return v
    def set(self,path,value):
        parent=self.get(path[:-1]); parent[path[-1]]=value; self.dirty=True; self.status.set_text('Unsaved changes — Save to apply.')
    def choices(self,path,value):
        k=path[-1]
        if k=='RAM_Percent' and path[:1]==('Stress',): return list(RAM_OPTIONS)
        if path==('OnOff','Mode'): return ['poweroff','reboot']
        if k in ('Option','support_f81439'): return ['n','y']
        if k in ('mode','interface'): return ['232','422','485','uart']+(['switchable'] if k=='interface' else [])
        if k=='wires': return [2,4]
        if k=='HDMI': return ['1080p','720p','480p','1920x1080','1280x720','640x480']
        if k in ('EMMC','SDCARD'): return sorted(p for p in glob.glob('/dev/mmcblk[0-9]*') if re.fullmatch(r'/dev/mmcblk\d+(?:p\d+)?',p))
        if k in ('dev1','dev2'): return [x.get('name','') for x in self.draft['Test_items'].get('UART',{}).get('devices',[]) if isinstance(x,dict)]
        if k=='name' and 'UART' in path: return ['auto']+sorted(glob.glob('/dev/ttyLP*')+glob.glob('/dev/ttymxc*')+glob.glob('/dev/ttyUSB*')+glob.glob('/dev/ttyACM*'))
        if k=='MiniCard': return ['auto']+sorted(glob.glob('/dev/ttyUSB*'))
        return None
    def field(self,path,value):
        Gtk=self.Gtk; options=self.choices(path,value)
        if type(value) is bool:
            w=Gtk.CheckButton(); w.set_active(value); w.connect('toggled',lambda w:self.set(path,w.get_active())); return w
        if path==('Stress','Duration'):
            box=Gtk.Box(spacing=6); n,u=duration_display(value,self.draft['Stress'].get('Duration_Unit'))
            amount=Gtk.SpinButton.new_with_range(1,604800,1); amount.set_value(n)
            unit=Gtk.ComboBoxText()
            for name in UNITS: unit.append(name,name)
            unit.set_active_id(u)
            def changed(*_):
                chosen=unit.get_active_id()
                if not chosen: return
                self.set(path,amount.get_value_as_int()*UNITS[chosen]); self.set(('Stress','Duration_Unit'),chosen)
            amount.connect('value-changed',changed); unit.connect('changed',changed)
            box.pack_start(amount,True,True,0); box.pack_start(unit,False,False,0)
            return box
        if path==('Stress','RAM_Percent'):
            w=Gtk.ComboBoxText()
            for n in RAM_OPTIONS: w.append(str(n),str(n)+'%')
            w.set_active_id(str(value)); w.connect('changed',lambda w:self.set(path,int(w.get_active_id())) if w.get_active_id() else None)
            return w
        if options is not None:
            # Editable choices preserve board-specific values, including disconnected devices.
            if type(value) is int:
                w=Gtk.ComboBoxText(); vals=list(dict.fromkeys(options+[value])); [w.append(str(v),str(v)) for v in vals]; w.set_active_id(str(value)); w.connect('changed',lambda w:self.set(path,int(w.get_active_id())) if w.get_active_id() else None); return w
            vals=list(dict.fromkeys([str(v) for v in options]+[str(value)]))
            if path==('OnOff','Mode') or path[-1] in ('Option','support_f81439','mode','interface','dev1','dev2'):
                w=Gtk.ComboBoxText(); [w.append(v,v) for v in vals]; w.set_active_id(str(value)); w.connect('changed',lambda w:self.set(path,w.get_active_id()) if w.get_active_id() is not None else None); return w
            w=Gtk.ComboBoxText.new_with_entry(); [w.append_text(v) for v in vals]; entry=w.get_child(); entry.set_text(str(value)); entry.connect('changed',lambda e:self.set(path,e.get_text())); return w
        if type(value) in (int,float):
            lo,hi=RANGES.get(path[-1],(-2147483648,2147483647)); lo=min(lo,value); hi=max(hi,value)
            w=Gtk.SpinButton.new_with_range(lo,hi,1 if type(value) is int else .1); w.set_digits(0 if type(value) is int else 3); w.set_value(value); w.connect('value-changed',lambda w:self.set(path,w.get_value_as_int() if type(value) is int else w.get_value())); return w
        if isinstance(value,str):
            w=Gtk.Entry(); w.set_text(value); w.connect('changed',lambda w:self.set(path,w.get_text())); return w
        return Gtk.Label(label='Null / unsupported value (preserved)',xalign=0)
    def default_item(self,path,values):
        if path[-1]=='devices': return {'name':'auto','interface':'232','support_f81439':'n','gpio':['gpio0 0','gpio0 1','gpio0 2']}
        if path[-1]=='test':
            names=self.choices(path+('dev1',),'') or ['auto']; return {'dev1':names[0],'dev2':names[0],'mode':'232','wires':2}
        if path[-1] in ('GPIO','LED','gpio'): return 'gpio0 0'
        if values: return copy.deepcopy(values[-1])
        return ''
    def list_change(self,path,op,index=0):
        values=self.get(path)
        if op=='add':
            value=self.default_item(path,values)
            if value is None: return
            values.append(value)
        elif op=='remove': values.pop(index)
        elif op=='up' and index>0: values[index-1],values[index]=values[index],values[index-1]
        elif op=='down' and index<len(values)-1: values[index+1],values[index]=values[index],values[index+1]
        self.set(path,values)
        self.render()
    def node(self,parent,path,depth=0):
        Gtk=self.Gtk; v=self.get(path); k=path[-1]; name=LABELS.get(k,str(k+1) if isinstance(k,int) else k)
        if isinstance(v,dict):
            frame=Gtk.Frame(label=name); b=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=6,margin=8); frame.add(b); parent.pack_start(frame,False,False,0)
            for key in v:
                if path==('Stress',) and key in ('Duration_Unit','Thermal_Limit_C'): continue
                if path==('OnOff',) and key=='Items':
                    frame=Gtk.Frame(label='I/O selection'); grid=Gtk.Grid(column_spacing=14,row_spacing=6,margin=8); frame.add(grid); b.pack_start(frame,False,False,0)
                    available=[n for n in self.draft['Order'] if n in self.control.scripts()]
                    for i,n in enumerate(available):
                        check=Gtk.CheckButton(label=n); check.set_active(n in v['Items']); grid.attach(check,i%3,i//3,1,1)
                        def toggle(w,name=n):
                            selected=set(self.get(('OnOff','Items')))
                            if w.get_active(): selected.add(name)
                            else: selected.discard(name)
                            self.set(('OnOff','Items'),[x for x in available if x in selected])
                        check.connect('toggled',toggle)
                    continue
                self.node(b,path+(key,),depth+1)
            if path==('Stress',):
                tip=Gtk.Label(label='RAM: requested share of MemAvailable, capped by 256 MiB / 5% reserve. Thermal guard: lowest valid trip 0/1 per zone. Duration: 5 seconds to 7 days.',xalign=0); tip.set_line_wrap(True); b.pack_start(tip,False,False,0)
            if path==('OnOff',):
                tip=Gtk.Label(label='Poweroff requires an external power controller. Save settings before starting OnOff Test.',xalign=0); tip.set_line_wrap(True); b.pack_start(tip,False,False,0)
            if 'UART' in path and 'devices' in path and isinstance(k,int):
                for optional,default in [('interface','232'),('support_f81439','n'),('gpio',['gpio0 0','gpio0 1','gpio0 2'])]:
                    if optional not in v:
                        btn=Gtk.Button(label='Add '+optional); btn.connect('clicked',lambda _,key=optional,val=default:(self.set(path+(key,),copy.deepcopy(val)),self.render())); b.pack_start(btn,False,False,0)
            if 'UART' in path and 'test' in path and isinstance(k,int) and 'wires' not in v:
                btn=Gtk.Button(label='Add wires'); btn.connect('clicked',lambda *_:(self.set(path+('wires',),4 if v.get('mode')=='422' else 2),self.render())); b.pack_start(btn,False,False,0)
        elif isinstance(v,list):
            frame=Gtk.Frame(label=name); box=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=6,margin=6); frame.add(box); parent.pack_start(frame,False,False,0)
            for i in range(len(v)):
                line=Gtk.Box(spacing=4); box.pack_start(line,False,False,0); content=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=2); line.pack_start(content,True,True,0); self.node(content,path+(i,),depth+1)
                buttons=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=2); line.pack_end(buttons,False,False,0)
                for text,op,enabled in [('↑','up',i>0),('↓','down',i<len(v)-1),('−','remove',True)]:
                    b=Gtk.Button(label=text); b.set_sensitive(enabled); b.connect('clicked',lambda _,op=op,i=i:self.list_change(path,op,i)); buttons.pack_start(b,False,False,0)
            b=Gtk.Button(label='Add entry'); b.connect('clicked',lambda *_:self.list_change(path,'add')); box.pack_start(b,False,False,0)
        else:
            row=Gtk.Box(spacing=8); parent.pack_start(row,False,False,0); l=Gtk.Label(label=name,xalign=0); l.set_line_wrap(True); l.set_size_request(150,-1); row.pack_start(l,False,False,0); row.pack_start(self.field(path,v),True,True,0)
    def render(self):
        for child in self.form.get_children(): self.form.remove(child)
        category=self.menu.get_active_id()
        if category and category in self.categories:
            for path in self.categories[category][1]: self.node(self.form,path)
        self.form.show_all()
    def save(self,commit):
        try:
            self.control.validate(self.draft)
            if commit:
                self.control.save_config(json.dumps(self.draft),expected=self.original); self.reload(); self.on_save()
            self.notice('Configuration saved; backup: defconfig.json.bak' if commit else 'Configuration valid (structure only, not a hardware check).')
        except Exception as e: self.notice('Configuration error: '+str(e))
    def set_sensitive(self,ready):
        for w in (self.form,self.save_button,self.reload_button,self.validate_button,self.load_button): w.set_sensitive(ready)
