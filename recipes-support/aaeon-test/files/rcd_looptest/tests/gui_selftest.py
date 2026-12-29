#!/usr/bin/env python3
"""Exercise GUI decisions and callbacks using fake widgets (no GTK/Wayland needed)."""
import importlib.util, json, sys, unittest
from pathlib import Path
from unittest.mock import Mock
ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT/'test_scripts'))
spec=importlib.util.spec_from_file_location('gui',ROOT/'test_scripts'/'powercycle-gui.py'); gui=importlib.util.module_from_spec(spec); spec.loader.exec_module(gui)
from config_gui import Editor
from stress_gui import Page

class Menu:
    def __init__(self): self.active=None; self.items={}
    def get_active_id(self): return self.active
    def remove_all(self): self.items={}; self.active=None
    def append(self,k,v): self.items[k]=v
    def set_active_id(self,k): self.active=k if k in self.items else None; return self.active is not None
    def set_active(self,i): self.active=list(self.items)[i]

class Label:
    def __init__(self): self.classes=set(); self.text=''
    def get_style_context(self): return self
    def remove_class(self,c): self.classes.discard(c)
    def add_class(self,c): self.classes.add(c)
    def set_text(self,t): self.text=t

class Tests(unittest.TestCase):
    def setUp(self):
        self.data={'Order':['USB','LAN'],'Test_items':{'LAN':2,'USB':{},'RTC':0},'Machine':'test'}
        self.scripts=['LAN','RTC','USB']
    def test_default_selection_order(self):
        names,avail,sel,order=gui.manual_selection(self.data,self.scripts)
        self.assertEqual(names,['USB','LAN','RTC']); self.assertEqual(sel,{'USB','LAN'}); self.assertEqual(order,['USB','LAN'])
    def test_real_default_config(self):
        data=json.loads((ROOT/'test_scripts'/'defconfig.json').read_text()); names,avail,sel,order=gui.manual_selection(data,gui.control.scripts())
        self.assertEqual(sel,set(data['Order'])); self.assertEqual(names[:len(order)],order); self.assertNotIn('LED',sel); self.assertNotIn('MiniCard',sel)
    def test_preserve_temporary_choices(self):
        self.assertEqual(gui.manual_selection(self.data,self.scripts,['USB','LAN'],{'RTC'})[2],{'RTC'})
        self.assertEqual(gui.manual_selection(self.data,self.scripts,['USB','LAN'],set())[2],set())
    def test_changed_order_and_missing_script(self):
        self.assertEqual(gui.manual_selection(self.data,['LAN','RTC'],['LAN'],{'RTC'})[2],{'LAN'})
        self.assertEqual(gui.manual_selection(self.data,self.scripts,['USB','LAN'],None)[2],{'USB','LAN'})
    def test_hide_order_and_route_config(self):
        editor=Editor.__new__(Editor); editor.menu=Menu(); editor.draft=self.data; editor.render=Mock(); editor.rebuild_menu()
        self.assertNotIn('order',editor.categories); self.assertNotIn('Test Order',editor.menu.items.values()); self.assertEqual(editor.draft['Order'],['USB','LAN'])
        self.assertEqual(editor.io_category(),'item:USB'); self.assertEqual(editor.io_category('LAN'),'item:LAN'); editor.menu.set_active_id('item:RTC'); self.assertEqual(editor.io_category(),'item:RTC'); self.assertEqual(editor.io_category('missing'),'item:RTC')
        self.assertIn('onoff',editor.categories); self.assertIn('stress',editor.categories)
    def test_one_button_toggle(self):
        page=Page.__new__(Page); page.view_mode='bars'; page.stack=Mock(); page.view_button=Mock(); page.apply_view()
        page.stack.set_visible_child_name.assert_called_with('bars'); page.view_button.set_label.assert_called_with('Show Numbers')
        page.toggle_view(); page.stack.set_visible_child_name.assert_called_with('numbers'); page.view_button.set_label.assert_called_with('Show Bars')
        page.toggle_view(); page.stack.set_visible_child_name.assert_called_with('bars')
    def test_result_style_and_reason(self):
        page=Page.__new__(Page); page.status=Label(); page.result_reason=Label()
        for status,cls in [('PASS','pass'),('FAIL','fail'),('RUNNING','running'),('INTERRUPTED','interrupted'),('ERROR','fail'),('IDLE',None)]:
            page.show_result({'status':status,'reason':'example' if status=='FAIL' else ''})
            self.assertEqual(page.status.text,'NOT RUN' if status=='IDLE' else status)
            self.assertEqual(page.status.classes,{cls} if cls else set()); self.assertEqual(page.result_reason.text,'example' if status=='FAIL' else '')

if __name__=='__main__': unittest.main(verbosity=2)
