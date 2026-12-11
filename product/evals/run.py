#!/usr/bin/env python3
"""Ask Stillhere's real desktop server the eval questions and save every answer. See SPEC.md.

  python3 product/evals/run.py baseline                      # all 25 questions -> results/baseline.json and .md
  python3 product/evals/run.py try --only outage-3 --times 5 # one question, five times

Needs an Ollama with the app's models. --ollama HOST:PORT says where (default 127.0.0.1:11434).
Needs app-venv, and the Utah map in apps/desktop/server/data/maps. Uses a throwaway data folder, so it never
touches real chats, pins or locations.
"""
import argparse,hashlib,http.client,json,os,re,subprocess,tempfile,time
from pathlib import Path

HERE=Path(__file__).resolve().parent;REPO=HERE.parents[1]
SERVER=REPO/'apps/desktop/server/server.py';PORT=8798

def ask(question):
 c=http.client.HTTPConnection('127.0.0.1',PORT,timeout=600)
 c.request('POST','/api/chat',json.dumps({'messages':[{'role':'user','content':question}]}),{'Content-Type':'application/json'})
 out={'answer':'','sources':[],'places':[],'unverified':[],'truncated':False}
 for raw in c.getresponse():
  e=json.loads(raw)
  if e['type']=='token':out['answer']+=e['text']
  elif e['type'] in ('sources','places'):out[e['type']]=e[e['type']]
  elif e['type']=='done':
   if e['text'] is not None:out['answer']=e['text']
   out.update(unverified=e['unverified'],truncated=e['truncated'],stats=e['stats'])
  elif e['type']=='error':raise RuntimeError(e['message'])
 c.close();return out

def checks(q,r):
 """The mechanical part of grading. Returns a list of problems; reading the answer is still needed."""
 bad=[];sources={str(s['n']):s for s in r['sources']};places={'M'+str(p['m']):p for p in r['places']}
 cited=set(re.findall(r'\[(M?\d+)\]',r['answer']))
 if not r['answer'].strip():bad.append('empty answer')
 for c in sorted(cited-set(sources)-set(places)):bad.append(f'cites [{c}], which does not exist')
 lib=[sources[c]['path'] for c in cited if c in sources]
 if q.get('cite') and not any(w in p for w in q['cite'] for p in lib):bad.append('does not cite '+' or '.join(q['cite']))
 if q.get('no_library_cite') and lib:bad.append('cites a guide, but none covers this')
 if q.get('map_cite') and not any(q['map_cite'] in places[c]['text'] for c in cited if c in places):bad.append('does not cite the map item '+q['map_cite'])
 if r['truncated']:bad.append('cut off at the length limit')
 return bad

def main():
 a=argparse.ArgumentParser();a.add_argument('label');a.add_argument('--only',help='question ids, comma separated')
 a.add_argument('--times',type=int,default=1);a.add_argument('--ollama',default='127.0.0.1:11434');a=a.parse_args()
 spec=json.loads((HERE/'questions.json').read_text());qs=spec['questions']
 if a.only:qs=[q for q in qs if q['id'] in a.only.split(',')]
 rows=[];started=time.strftime('%Y-%m-%d %H:%M')
 with tempfile.TemporaryDirectory() as tmp:
  data=Path(tmp);(data/'maps').mkdir()
  for f in (REPO/'apps/desktop/server/data/maps').glob('UT.*'):(data/'maps'/f.name).symlink_to(f)
  log=open(data/'server.log','w')
  p=subprocess.Popen([REPO/'app-venv/bin/python',SERVER,str(PORT)],env={**os.environ,'STILLHERE_DATA':tmp,'STILLHERE_OLLAMA':a.ollama,'PYTHONDONTWRITEBYTECODE':'1'},stdout=log,stderr=log)
  try:
   for _ in range(60):
    try:
     c=http.client.HTTPConnection('127.0.0.1',PORT,timeout=5);c.request('GET','/api/health');h=json.loads(c.getresponse().read());c.close();break
    except OSError:
     if p.poll() is not None:raise SystemExit((data/'server.log').read_text())
     time.sleep(.5)
   if not h.get('chat_model_installed'):raise SystemExit(f'No chat model at Ollama {a.ollama}: {h}')
   for q in qs:
    for i in range(a.times):
     (data/'location.json').write_text(json.dumps(spec['location'] if q['location'] else None))
     (data/'pins.json').write_text(json.dumps(spec['pins'] if q['pins'] else []))
     r=ask(q['question']);r['problems']=checks(q,r)
     r['sources']=[{k:s[k] for k in ('n','title','page','path','cosine')} for s in r['sources']]
     r['places']=[{k:x[k] for k in ('m','text')} for x in r['places']]
     rows.append({'id':q['id'],'group':q['group'],'question':q['question'],'try':i+1,**r})
     print(q['id'],i+1,r['stats']['seconds'],'s',r['problems'] or 'ok',flush=True)
  finally:p.terminate();p.wait()
 git=lambda *x:subprocess.run(['git',*x],cwd=REPO,capture_output=True,text=True).stdout.strip()
 sha=lambda f:hashlib.sha256(f.read_bytes()).hexdigest()[:12]
 meta={'label':a.label,'started':started,'model':h['chat_model'],'commit':git('rev-parse','--short','HEAD'),'server_py':sha(SERVER),'questions':sha(HERE/'questions.json')}
 out=HERE/'results';out.mkdir(exist_ok=True)
 (out/f'{a.label}.json').write_text(json.dumps({**meta,'answers':rows},indent=1,ensure_ascii=False))
 md=[f'# Answers: {a.label}','',f"{meta['model']}, {started}, server.py {meta['server_py']}, questions {meta['questions']}",'']
 for r in rows:
  md+=[f"## {r['id']}"+(f" (try {r['try']})" if a.times>1 else ''),'',f"**{r['question']}**",'',r['answer'],'']
  md+=['Sources shown: '+('; '.join(f"[{s['n']}] {s['title']}"+(f" p{s['page']}" if s['page'] else '') for s in r['sources']) or 'none'),'']
  if r['places']:md+=['Map items: '+'; '.join(f"[M{x['m']}] {x['text']}" for x in r['places']),'']
  if r['problems'] or r['unverified']:md+=[f"Automatic checks: {r['problems']}, unverified numbers {r['unverified']}",'']
 (out/f'{a.label}.md').write_text('\n'.join(md))
if __name__=='__main__':main()
