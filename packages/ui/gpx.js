// Pins to and from GPX 1.1, the waypoint file every GPS app and handheld reads (Gaia, CalTopo, OsmAnd, Garmin).
// Our own fields (pin kind and id) ride in <extensions>, so a round trip through Stillhere keeps them and other apps
// ignore them. Importing from another app guesses the kind from the waypoint's type or symbol.

const NS='https://www.stillhereoffline.com/gpx/1';
const xml=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&apos;'}[c]));

export function toGPX(pins,kinds,title='Stillhere pins'){
 const w=pins.map(p=>` <wpt lat="${p.lat}" lon="${p.lng}">
  <name>${xml(p.label||'Untitled pin')}</name>${p.note?`\n  <desc>${xml(p.note)}</desc>`:''}
  <type>${xml(kinds[p.kind]?.[0]||kinds.other[0])}</type>
  <extensions><sh:kind>${xml(p.kind||'other')}</sh:kind><sh:id>${xml(p.id)}</sh:id></extensions>
 </wpt>`).join('\n');
 return `<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="Stillhere" xmlns="http://www.topografix.com/GPX/1/1" xmlns:sh="${NS}">
 <metadata><name>${xml(title)}</name><time>${new Date().toISOString()}</time></metadata>
${w}
</gpx>
`;
}

// Words in another app's type or symbol, and the pin kind they mean.
const GUESS=[[/water|spring|well|drink|fountain/i,'water'],[/shelter|camp|tent|cabin|hut|lodg|bivouac/i,'shelter'],
 [/medic|hospital|first.?aid|clinic|doctor|pharmac|aed/i,'medical'],[/danger|hazard|warning|caution|avoid/i,'danger'],
 [/cache|suppl|food|store|fuel|gas|depot/i,'supplies'],[/meet|rally|rendezvous|muster|gather/i,'meeting']];

/** Waypoints in a GPX file as pins ({id, lng, lat, label, note, kind}); throws if it isn't GPX. */
export function fromGPX(text,kinds){
 const doc=new DOMParser().parseFromString(text,'application/xml');
 if(doc.querySelector('parsererror')||doc.documentElement.localName!=='gpx')throw new Error('That file isn’t GPX.');
 const kid=(el,name)=>[...el.children].find(c=>c.localName===name);
 const txt=(el,name)=>(kid(el,name)?.textContent||'').trim();
 const out=[];
 for(const w of doc.getElementsByTagNameNS('*','wpt')){
  const lat=+w.getAttribute('lat'),lng=+w.getAttribute('lon');
  if(!Number.isFinite(lat)||!Number.isFinite(lng)||Math.abs(lat)>90||Math.abs(lng)>180)continue;
  const ext=w.getElementsByTagNameNS(NS,'kind')[0]?.textContent.trim();
  const hint=[txt(w,'type'),txt(w,'sym'),txt(w,'name')].join(' ');
  const kind=kinds[ext]?ext:(GUESS.find(([re])=>re.test(hint))?.[1]||'other');
  const note=[txt(w,'desc'),txt(w,'cmt')].filter((s,i,a)=>s&&a.indexOf(s)===i).join('\n');
  out.push({id:w.getElementsByTagNameNS(NS,'id')[0]?.textContent.trim().slice(0,64)||'',
   lng:+lng.toFixed(6),lat:+lat.toFixed(6),label:txt(w,'name').slice(0,80),note:note.slice(0,1000),kind});
 }
 return out;
}
