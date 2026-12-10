"""Aggregate the main thread of a /usr/bin/sample file: the app frames, by their deepest count. args: FILE [TOP] [include SwiftUI 0|1]"""
import re, sys
lines=open(sys.argv[1]).read().split('\n')
start=None
for i,l in enumerate(lines):
    if 'Main Thread' in l and re.match(r'^\s+\d+ Thread_', l): start=i; break
end=start+1
while end < len(lines) and not re.match(r'^\s{4}\d+ Thread_', lines[end]): end+=1
agg={}
for l in lines[start:end]:
    m=re.match(r'^([\s\+\!\:\|]*)(\d+)\s+(.*?)\s+\(in ([^)]+)\)', l)
    if not m: continue
    cnt=int(m.group(2)); sym=m.group(3); lib=m.group(4)
    if lib=='VerbinalCode' or 'SwiftUI' in lib and int(sys.argv[3] if len(sys.argv)>3 else 0):
        key=re.sub(r'\s+\+ \d+.*','',sym)[:140]
        agg[key]=max(agg.get(key,0),cnt)
for k,v in sorted(agg.items(), key=lambda x:-x[1])[:int(sys.argv[2]) if len(sys.argv)>2 else 40]:
    print(v,k)
