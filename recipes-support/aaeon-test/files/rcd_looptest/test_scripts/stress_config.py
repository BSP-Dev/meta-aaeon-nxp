"""Stress schema; duration is persisted in seconds for compatibility."""
RAM_OPTIONS=(50,60,70,80,90,95)
UNITS={'second':1,'minute':60,'hour':3600,'day':86400}
DEFAULTS=dict(CPU=True,RAM=True,Duration=600,RAM_Percent=60,CPU_Workers=0,Sample_Interval=2)

def duration_seconds(amount,unit):
    if type(amount) is not int or unit not in UNITS: raise ValueError('Invalid duration or unit')
    seconds=amount*UNITS[unit]
    if not 5<=seconds<=604800: raise ValueError('Duration must be 5 seconds to 7 days')
    return seconds

def duration_display(seconds,unit=None):
    if unit in UNITS and seconds%UNITS[unit]==0: return seconds//UNITS[unit],unit
    for u,m in reversed(tuple(UNITS.items())):
        if seconds%m==0: return seconds//m,u
    return seconds,'second'

def settings(data):
    raw=data.get('Stress',{})
    if not isinstance(raw,dict): raise ValueError('Stress must be an object')
    s={**DEFAULTS,**raw}
    s.pop('Thermal_Limit_C',None) # obsolete global guard; original file not modified
    for k in ('CPU','RAM'):
        if type(s[k]) is not bool: raise ValueError(f'Stress.{k} must be boolean')
    if not (s['CPU'] or s['RAM']): raise ValueError('Enable CPU or RAM stress')
    for k,lo,hi in [('Duration',5,604800),('CPU_Workers',0,256),('Sample_Interval',1,5)]:
        if type(s[k]) is not int or not lo<=s[k]<=hi: raise ValueError(f'Stress.{k}: expected integer {lo}..{hi}')
    if type(s['RAM_Percent']) is not int or s['RAM_Percent'] not in RAM_OPTIONS: raise ValueError('Stress.RAM_Percent: select 50, 60, 70, 80, 90 or 95')
    if 'Duration_Unit' in s and s['Duration_Unit'] not in UNITS: raise ValueError('Invalid Duration_Unit')
    return s
