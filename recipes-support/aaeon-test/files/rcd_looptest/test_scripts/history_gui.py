"""GTK3 history page; GTK imported by main application."""
import json
import threading
import rcd_history as history


def build(window, Gtk, GLib):
    class HistoryPage(Gtk.Box):
        def __init__(self):
            super().__init__(orientation=Gtk.Orientation.VERTICAL,spacing=6,margin=8)
            self.entries={}; self.selected=None; self.report=None; self.serial=0; self.scan_serial=0; self.scan_busy=False
            toolbar=Gtk.Box(spacing=6); self.pack_start(toolbar,False,False,0)
            self.filter=Gtk.ComboBoxText()
            for name in ('All records','I/O Loop','CLI Loop','Power Cycle','Stress Test'): self.filter.append_text(name)
            self.filter.set_active(0); self.filter.connect('changed',lambda *_:self.populate())
            toolbar.pack_start(self.filter,False,False,0)
            refresh=Gtk.Button(label='Refresh History'); refresh.connect('clicked',lambda *_:self.reload()); toolbar.pack_end(refresh,False,False,0)
            self.info=window.label('Select a recorded test. History is read-only.','muted'); toolbar.pack_start(self.info,True,True,0)
            self.records=Gtk.ListStore(str,str,str,str)
            self.list=Gtk.TreeView(model=self.records)
            for i,name in enumerate(('Recorded time (local)','Test type','Record')):
                c=Gtk.TreeViewColumn(name,Gtk.CellRendererText(),text=i); c.set_expand(i==2); self.list.append_column(c)
            self.list.get_selection().connect('changed',self.select_record)
            sc=Gtk.ScrolledWindow(); sc.set_min_content_height(90); sc.add(self.list)
            self.pack_start(sc,True,True,0)
            self.heading=window.label('No record selected','status'); self.heading.set_line_wrap(True); self.pack_start(self.heading,False,False,0)
            metrics=Gtk.Box(homogeneous=True,spacing=5); self.pack_start(metrics,False,False,0)
            self.metrics={}; self.metric_titles={}
            for title,key,style in [('COMPLETED','completed',''),('PASS','passed','pass'),('FAIL','failed','fail'),('INTERRUPTED','interrupted','')]:
                card=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=1); card.get_style_context().add_class('card')
                lab=window.label(title,'muted'); val=window.label('—','metric'); self.metric_titles[key]=lab
                if style: val.get_style_context().add_class(style)
                card.pack_start(lab,False,False,0); card.pack_start(val,False,False,0); metrics.pack_start(card,True,True,0); self.metrics[key]=val
            self.results=Gtk.ListStore(str,str,str,str,str,str,str,str)
            self.tree=Gtk.TreeView(model=self.results)
            for i,name in enumerate(('I/O','PASS','FAIL','Interrupted','Last #','Last result','RC')):
                c=Gtk.TreeViewColumn(name,Gtk.CellRendererText(),text=i,**({'foreground':7} if i==5 else {})); c.set_expand(i in (0,5)); self.tree.append_column(c)
            self.tree.connect('row-activated',lambda *_:self.logs(True))
            sc=Gtk.ScrolledWindow(); sc.set_min_content_height(110); sc.add(self.tree); self.pack_start(sc,True,True,0)
            self.note=window.label('','muted'); self.note.set_max_width_chars(72); self.note.set_single_line_mode(True)
            from gi.repository import Pango
            self.note.set_ellipsize(Pango.EllipsizeMode.END); self.pack_start(self.note,False,False,0)
            actions=Gtk.Box(spacing=6); self.pack_start(actions,False,False,0)
            self.log_button=Gtk.Button(label='Details / Log'); self.log_button.connect('clicked',lambda *_:self.logs(False))
            self.cfg_button=Gtk.Button(label='Configuration'); self.cfg_button.connect('clicked',lambda *_:self.config())
            self.cycle_button=Gtk.Button(label='Cycle Results'); self.cycle_button.connect('clicked',lambda *_:self.cycles())
            self.info_button=Gtk.Button(label='Record Info'); self.info_button.connect('clicked',lambda *_:self.dialog('Record information',self.note.get_tooltip_text() or 'No information'))
            for b in (self.log_button,self.cfg_button,self.cycle_button,self.info_button): actions.pack_start(b,True,True,0); b.set_sensitive(False)
        def reload(self):
            if self.scan_busy: return
            self.scan_busy=True; self.scan_serial+=1; token=self.scan_serial
            self.info.set_text('Loading records…')
            def worker():
                try: data=history.catalog(); error=None
                except Exception as exc: data=[]; error=str(exc)
                GLib.idle_add(self.loaded,token,data,error)
            threading.Thread(target=worker,daemon=True).start()
        def loaded(self,token,data,error):
            if window.dead or token!=self.scan_serial: return False
            self.scan_busy=False
            if error: self.info.set_text('History error: '+error); return False
            self.entries={e['key']:e for e in data}; self.populate(); return False
        def populate(self):
            keep=self.selected; self.records.clear(); filt=self.filter.get_active_text(); match=None
            for e in self.entries.values():
                if filt!='All records' and e['kind']!=filt: continue
                it=self.records.append([history.display_time(e['when']),e['kind'],e['label'],e['key']])
                if e['key']==keep: match=it
            self.info.set_text(f'{len(self.records)} record(s)')
            if len(self.records): self.list.get_selection().select_iter(match if match is not None else self.records.get_iter_first())
            else: self.clear('No stored test records found')
        def clear(self,text):
            self.serial+=1; self.selected=None; self.report=None; self.heading.set_text(text); self.results.clear(); self.note.set_text(''); self.note.set_tooltip_text(None)
            for val in self.metrics.values(): val.set_text('—')
            for b in (self.log_button,self.cfg_button,self.cycle_button,self.info_button): b.set_sensitive(False)
        def select_record(self,selection):
            model,it=selection.get_selected()
            if it is None: self.clear('No record selected'); return
            key=model[it][3]; self.clear('Loading test results…'); self.selected=key; token=self.serial; e=self.entries[key]
            def worker():
                try: data=history.report(e); error=None
                except Exception as exc: data=None; error=str(exc)
                GLib.idle_add(self.show_report,token,data,error)
            threading.Thread(target=worker,daemon=True).start()
        def show_report(self,token,data,error):
            if window.dead or token!=self.serial: return False
            if error: self.heading.set_text('Cannot read record: '+error); return False
            self.report=data; e=self.entries[self.selected]; unit=data['unit']; target=data.get('target')
            total=f"  |  Boot count: {self.fmt(data.get('total'))}" if unit=='Cycles' else ''
            target_text='Unlimited' if target==0 and unit=='Loops' else self.fmt(target)
            self.heading.set_text(f"{data['status']}  |  {data['machine']}  |  {unit} target: {target_text}{total}")
            self.metric_titles['completed'].set_text('COMPLETED '+unit.upper())
            for k,v in self.metrics.items(): v.set_text(self.fmt(data.get(k)))
            for name,r in data['items'].items():
                res=r.get('last_result'); color={'PASS':'#157343','FAIL':'#b42318','TIMEOUT':'#b42318','INTERRUPTED':'#a15c00'}.get(res,'#546679')
                self.results.append([name]+[self.fmt(r.get(k)) for k in ('passed','failed','interrupted','last_loop','last_result','exit_code')]+[color])
            notes=[f"Location: {e['path']}",f"Source: {data['source']}",f"Start: {data.get('started') or 'Unknown'}",f"End: {data.get('ended') or 'Unknown'}"]+data['warnings']
            self.note.set_text(' | '.join(notes)); self.note.set_tooltip_text('\n'.join(notes)); self.log_button.set_sensitive(True); self.cfg_button.set_sensitive(bool(data.get('config'))); self.cycle_button.set_sensitive(bool(data.get('cycles'))); self.info_button.set_sensitive(True)
            return False
        @staticmethod
        def fmt(v): return '—' if v is None else str(v)
        def dialog(self,title,content):
            d=Gtk.Dialog(title=title,transient_for=window,modal=True); d.set_default_size(700,420); d.add_button('Close',Gtk.ResponseType.CLOSE)
            view=Gtk.TextView(editable=False,monospace=True); view.get_buffer().set_text(content); sc=Gtk.ScrolledWindow(); sc.add(view); d.get_content_area().pack_start(sc,True,True,0); d.show_all(); d.run(); d.destroy()
        def config(self):
            if self.report and self.report.get('config'): self.dialog('Recorded configuration',json.dumps(self.report['config'],indent=2,ensure_ascii=False))
        def cycles(self):
            if not self.report: return
            d=Gtk.Dialog(title='Recorded power-cycle results',transient_for=window,modal=True); d.set_default_size(700,400); d.add_button('Close',Gtk.ResponseType.CLOSE)
            store=Gtk.ListStore(str,str,str,str,str)
            tree=Gtk.TreeView(model=store)
            for i,name in enumerate(('Cycle','Result','Start','End','Action')):
                c=Gtk.TreeViewColumn(name,Gtk.CellRendererText(),text=i); c.set_expand(i in (2,3)); tree.append_column(c)
            cycles=self.report.get('cycles',[])
            for r in reversed(cycles): store.append([self.fmt(r.get(k)) for k in ('number','result','start','end','action')])
            sc=Gtk.ScrolledWindow(); sc.add(tree); d.get_content_area().pack_start(sc,True,True,0)
            def detail(_,path,col):
                idx=path.get_indices()[0]; self.dialog('Cycle '+str(cycles[-1-idx]['number']),json.dumps(cycles[-1-idx],indent=2,ensure_ascii=False))
            tree.connect('row-activated',detail); d.show_all(); d.run(); d.destroy()
        def logs(self,selected_only):
            if not self.report or self.selected not in self.entries: return
            item=None
            if selected_only:
                model,it=self.tree.get_selection().get_selected(); item=model[it][0] if it is not None else None
            try: paths=history.log_paths(self.entries[self.selected],item)
            except OSError as exc: self.dialog('Log error',str(exc)); return
            if not paths: self.dialog('Historical log','No saved log file is available for this selection.'); return
            d=Gtk.Dialog(title='Historical logs',transient_for=window,modal=True); d.set_default_size(700,420); d.add_button('Close',Gtk.ResponseType.CLOSE)
            box=d.get_content_area(); combo=Gtk.ComboBoxText(); box.pack_start(combo,False,False,0)
            view=Gtk.TextView(editable=False,monospace=True); sc=Gtk.ScrolledWindow(); sc.add(view); box.pack_start(sc,True,True,0)
            for i,(name,p) in enumerate(paths): combo.append(str(i),name)
            def changed(*_):
                i=combo.get_active()
                if i<0: return
                try: value=history.tail(paths[i][1])
                except OSError as exc: value=str(exc)
                view.get_buffer().set_text(value)
            combo.connect('changed',changed); combo.set_active(0); d.show_all(); d.run(); d.destroy()
    return HistoryPage()
