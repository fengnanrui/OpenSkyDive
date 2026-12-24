"""Optional host relay for the two *test* executables. See docs/PORTS.md.
Never run as a service. Only three known fixture screens are eligible.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import time
from urllib import request

ROOT=Path(__file__).resolve().parents[1]
WIN=ROOT/'.build/ports/fixture'
ANDROID='/sdcard/Android/data/app.openskydive.agent/files/'
GOAL='Fill Draft with Juniper, preview it, then report the confirmed preview.'
HISTORY=['replace Draft verified','press Preview verified']
PROMPT=(ROOT/'Ports/shared/instructions.txt').read_text().rstrip()

def require(ok):
    if not ok:
        raise ValueError('Unexpected fixture content. Stopped.')

def validate(raw, index):
    data=json.loads(raw)
    a,b=data['messages']
    require(a['content'].rstrip()==PROMPT and a['role']=='system' and b['role']=='user')
    observed=json.loads(b['content'])
    require(observed['goal']==GOAL and observed['history']==HISTORY[:index])
    controls=observed['controls']
    require(len(controls)==3 and {n['name'] for n in controls}==
            {'Draft','Preview','Waiting' if index<2 else 'Preview: Juniper'})
    for item in controls:
        require(set(item)=={'id','name','actions','role','empty'})
        require(type(item['id']) is int and 1<=item['id']<=60 and type(item['empty']) is bool)
        require(item['role'] in {'ControlType.Edit','ControlType.Button','ControlType.Text',
                                 'android.widget.EditText','android.widget.Button','android.widget.TextView'})
        require(item['actions'] in (['read'],['read','press'],['read','replace']))
    return {'goal':GOAL,'controls':controls,'history':HISTORY[:index]}

class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self,*args):return None

def infer(observation):
    messages=[{'role':'system','content':PROMPT},{'role':'user','content':json.dumps(observation)}]
    body={'messages':messages,'model':os.environ['OPENAI_MODEL'],'store':False}
    req=request.Request('https://api.openai.com/v1/chat/completions',data=json.dumps(body).encode(),
        headers={'Authorization':'Bearer '+os.environ['OPENAI_API_KEY'],'Content-Type':'application/json'})
    with request.build_opener(NoRedirect).open(req,timeout=60) as result:
        text=json.load(result)['choices'][0]['message']['content']
    require(len(text)<2048)
    step=json.loads(text)
    require(step['operation'] in {'press','replace','done'})
    print('Received',step['operation'],'target',step.get('target'),flush=True)
    return json.dumps({'choices':[{'message':{'content':text}}]}).encode()

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--emulator',help='ADB serial of the isolated Android emulator. Default is the Windows fixture folder.')
    emulator=parser.parse_args().emulator
    def adb(command,**kwargs):
        return subprocess.run(['adb','-s',emulator,'shell',command],capture_output=True,timeout=8,**kwargs)
    if emulator:
        require(re.fullmatch(r'emulator-\d+',emulator))
    else:
        WIN.mkdir(parents=True,exist_ok=True)
    for i in range(3):
        query,reply=f'request{i}.json',f'reply{i}.json'
        deadline=time.monotonic()+90
        while time.monotonic()<deadline:
            if emulator:
                response=adb('cat '+ANDROID+query)
                if response.returncode==0:
                    raw=response.stdout
                    break
            elif (WIN/query).is_file():
                raw=(WIN/query).read_bytes()
                break
            time.sleep(.35)
        else:raise TimeoutError('Waiting for '+query)
        data=infer(validate(raw,i))
        if emulator:
            target=ANDROID+reply
            adb('cat > '+target+'.tmp && mv '+target+'.tmp '+target,input=data,check=True)
        else:
            with (WIN/'reply.partial').open('xb') as out:out.write(data)
            (WIN/'reply.partial').rename(WIN/reply)

if __name__=='__main__':main()
