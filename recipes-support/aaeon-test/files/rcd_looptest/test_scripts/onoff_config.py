"""Persisted OnOff defaults; old configurations remain valid."""
DEFAULTS=dict(Mode='poweroff',Cycles=0,Boot_Settle=15,Shutdown_Delay=30,Timeout=300,Stop_On_Fail=False)

def settings(data):
    order=data['Order']; default_items=[n for n in order if n not in ('CPU','RAM')] or list(order)
    raw=data.get('OnOff',{})
    if not isinstance(raw,dict): raise ValueError('OnOff must be an object')
    s={**DEFAULTS,'Items':default_items,**raw}
    if s['Mode'] not in ('poweroff','reboot'): raise ValueError('OnOff.Mode: poweroff or reboot')
    for k,lo,hi in [('Cycles',0,1000000),('Boot_Settle',0,3600),('Shutdown_Delay',0,3600),('Timeout',1,86400)]:
        if type(s[k]) is not int or not lo<=s[k]<=hi: raise ValueError(f'OnOff.{k}: expected {lo}..{hi}')
    if type(s['Stop_On_Fail']) is not bool: raise ValueError('OnOff.Stop_On_Fail must be boolean')
    items=s['Items']
    if not isinstance(items,list) or not items or any(not isinstance(n,str) or n not in data['Test_items'] or n not in order for n in items) or len(items)!=len(set(items)): raise ValueError('OnOff.Items: select unique configured tests')
    return s
