// Offline map tab: MapLibre rendering vector tiles served by the local server from the installed state files,
// plus the "Map regions" picker for downloading/removing states. Everything here works offline except downloads.
import * as maplibregl from './vendor/maplibre-gl.mjs';
import * as geo from './coords.js';
import {toGPX,fromGPX} from './gpx.js';
// MapLibre only finds its worker by itself on http(s) pages; the iPhone app serves this page from stillhere://.
maplibregl.setWorkerUrl(new URL('./vendor/maplibre-gl-worker.mjs', import.meta.url).href);

const $=s=>document.querySelector(s);
const esc=s=>String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const gb=b=>b>=1e9?(b/1e9).toFixed(1)+' GB':Math.round(b/1e6)+' MB';
let map=null,info=null,poll=null,installedKey='',selected=new Set(),filter='';
let mapReady=null;    // resolves once the map's first 'load' event has fired
let userMoved=false;   // until the person pans/zooms, keep the downloaded states framed as the window settles
let outlines=null;     // simplified state outlines (vendor/states.geojson, built by maps-build/make_outlines.py)
const outlinesReady=fetch('/vendor/states.geojson').then(r=>r.json()).then(d=>{outlines=d;updateOverlays();updateHint()}).catch(e=>console.warn('No state outlines',e));

function flavor(){return matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light'}
function style(version){
 const o=location.origin,f=flavor();
 return {version:8,
  glyphs:o+'/vendor/fonts/{fontstack}/{range}.pbf',
  sprite:o+'/vendor/sprites/'+f,
  sources:{protomaps:{type:'vector',tiles:[o+'/tiles/{z}/{x}/{y}.mvt?v='+version],maxzoom:15,
   attribution:'<a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">© OpenStreetMap contributors</a> · <a href="https://protomaps.com" target="_blank" rel="noopener">Protomaps</a>'}},
  layers:window.basemaps.layers('protomaps',window.basemaps.namedFlavor(f),{lang:'en'})};
}
function dark(){return flavor()==='dark'}
function unionBounds(installed){
 const b=Object.values(installed).map(s=>s.bounds);if(!b.length)return null;
 return [[Math.min(...b.map(x=>x[0])),Math.min(...b.map(x=>x[1]))],[Math.max(...b.map(x=>x[2])),Math.max(...b.map(x=>x[3]))]];
}

async function load(){
 info=await fetch('/api/maps').then(r=>r.json());
 // Tile cache key: which state files are installed, with their sizes, so a replaced file gets fresh tiles.
 const key=Object.keys(info.installed).sort().map(c=>c+info.installed[c].bytes).join(',');
 const any=key.length>0;
 $('#mapEmpty').hidden=any;$('#mapChips').hidden=!any;
 if(any&&!map){
  // Come back to where the person left the map (survives a refresh); otherwise frame the downloaded states.
  let cam=null;try{cam=JSON.parse(localStorage.getItem('mapCamera'))}catch{}
  if(cam&&Array.isArray(cam.center))userMoved=true;else cam=null;
  map=new maplibregl.Map({container:'map',style:style(key),...(cam?{center:cam.center,zoom:cam.zoom,bearing:cam.bearing||0}:{bounds:unionBounds(info.installed),fitBoundsOptions:{padding:20}}),attributionControl:{compact:true},maxZoom:17});
  mapReady=new Promise(r=>map.once('load',r));
  // The credits (the ⓘ, bottom right) start folded; MapLibre opens them until the first drag otherwise.
  map.once('idle',()=>map.getContainer().querySelector('.maplibregl-ctrl-attrib.maplibregl-compact-show')?.classList.remove('maplibregl-compact-show'));
  map.on('moveend',()=>{if(!userMoved)return;const c=map.getCenter();try{localStorage.setItem('mapCamera',JSON.stringify({center:[+c.lng.toFixed(5),+c.lat.toFixed(5)],zoom:+map.getZoom().toFixed(2),bearing:+map.getBearing().toFixed(1)}))}catch{}});
  // The map is often created while the window or sidebar is still settling; refit until the person moves it themselves.
  new ResizeObserver(()=>{map.resize();if(!userMoved&&info&&Object.keys(info.installed).length)map.fitBounds(unionBounds(info.installed),{padding:20,duration:0})}).observe(document.getElementById('map'));
  map.on('movestart',e=>{if(e.originalEvent)userMoved=true});
  map.on('error',e=>console.error('Map error:',e.error?.message||e.error||e));
  map.on('style.load',addOverlays);   // also after the light/dark style swap, which drops runtime layers
  map.on('moveend',updateHint);
  map.on('click',onMapClick);
  bindPinEvents();
  loadPins();loadMe();
  map.addControl(new maplibregl.NavigationControl({visualizePitch:false}),'top-right');
  map.addControl({onAdd(){const r=$('#mapRail');r.hidden=false;return r},onRemove(){}},'top-right');   // tools column under the zoom buttons
  map.addControl(new maplibregl.ScaleControl({unit:'imperial'}),'bottom-left');
  map.addControl(readoutControl,'bottom-left');
  bindCoordEvents();
  bindCompass();
 }else if(any&&key!==installedKey){
  // States were added/removed: re-request tiles and frame the new set.
  map.getSource('protomaps')?.setTiles([location.origin+'/tiles/{z}/{x}/{y}.mvt?v='+key]);
  map.fitBounds(unionBounds(info.installed),{padding:20,duration:0});
 }
 installedKey=key;
 updateOverlays();updateHint();
 if(!$('#regions').hidden)renderRegions();
 const busy=Object.values(info.jobs||{}).some(j=>j.state==='downloading');
 clearTimeout(poll);if(busy)poll=setTimeout(load,1000);
}

function renderRegions(){
 const inst=info.installed,jobs=info.jobs||{};
 const cat=(info.catalog?.states)||[];
 const byCode=new Map(cat.map(s=>[s.code,s]));
 for(const c of Object.keys(inst))if(!byCode.has(c))byCode.set(c,{code:c,name:c,bytes:inst[c].bytes});
 // Downloaded states first, then the rest alphabetically. A state that's downloading keeps its place (its progress
 // bar shows there) and moves to the top once it's done.
 const rank=s=>inst[s.code]?0:1;
 const rows=[...byCode.values()].sort((a,b)=>rank(a)-rank(b)||a.name.localeCompare(b.name)).filter(s=>!filter||s.name.toLowerCase().includes(filter)||s.code.toLowerCase()===filter);
 const used=Object.values(inst).reduce((n,s)=>n+s.bytes,0);
 $('#regionsNote').innerHTML=info.catalog_error?`<span class="warn">${esc(info.catalog_error)}</span>`:
  `Street-level maps of the states you pick, stored on this ${DEVICE}. Internet is needed only while downloading. Using ${gb(used)}.`;
 $('#regionsList').innerHTML=rows.map(s=>{
  const j=jobs[s.code];const installed=!!inst[s.code];
  let right;
  if(j&&j.state==='downloading'){const pct=j.total?Math.floor(100*j.done/j.total):0;right=`<span class="rprog"><span style="width:${pct}%"></span></span><span class="rsize">${pct}%</span>`}
  else if(installed)right=`<span class="rok">Downloaded</span><button class="rbtn" data-remove="${s.code}">Remove</button>`;
  else if(j&&j.state==='error')right=`<span class="warn" title="${esc(j.error||'')}">Failed</span><button class="rbtn" data-retry="${s.code}">Retry</button>`;
  else right=`<span class="rsize">${gb(s.bytes)}</span>`;
  const box=installed||(j&&j.state==='downloading')?'<span class="rbox"></span>':`<input type="checkbox" data-code="${s.code}" ${selected.has(s.code)?'checked':''} aria-label="Select ${esc(s.name)}">`;
  return `<label class="rrow">${box}<span class="rname">${esc(s.name)}</span>${right}</label>`;
 }).join('')||'<div class="rnone">No states match.</div>';
 const pick=[...selected].filter(c=>byCode.has(c)&&!inst[c]);
 const total=pick.reduce((n,c)=>n+(byCode.get(c).bytes||0),0);
 const btn=$('#regionsGo');btn.disabled=!pick.length;btn.textContent=pick.length?`Download ${pick.length} state${pick.length>1?'s':''} (${gb(total)})`:'Select states to download';
 $('#regionsList').querySelectorAll('input[data-code]').forEach(cb=>cb.onchange=()=>{cb.checked?selected.add(cb.dataset.code):selected.delete(cb.dataset.code);renderRegions()});
 $('#regionsList').querySelectorAll('[data-remove]').forEach(b=>b.onclick=async e=>{e.preventDefault();
  const name=byCode.get(b.dataset.remove)?.name||b.dataset.remove;
  if(!await window.appConfirm({title:`Remove the ${name} map?`,message:`It will be deleted from this ${DEVICE}. You can download it again later.`,ok:'Remove'}))return;
  await fetch('/api/maps/'+b.dataset.remove,{method:'DELETE'});load()});
 $('#regionsList').querySelectorAll('[data-retry]').forEach(b=>b.onclick=async e=>{e.preventDefault();await fetch(`/api/maps/${b.dataset.retry}/install`,{method:'POST'});load()});
}

$('#regionsGo').onclick=async()=>{
 const codes=[...selected].filter(c=>!info.installed[c]);selected.clear();
 // Downloads run one at a time on the server side per request; start them all and poll progress.
 for(const c of codes)await fetch(`/api/maps/${c}/install`,{method:'POST'});
 load();
};
$('#regionsSearch').oninput=e=>{filter=e.target.value.trim().toLowerCase();renderRegions()};
function openRegions(open){$('#regions').hidden=!open;if(open){$('#pinsPanel').hidden=true;setPlacing(false)}if(open){load().then(renderRegions);if(!TOUCH)$('#regionsSearch').focus()}}   // on a phone, focus would pop up the keyboard over the list
$('#regionsBtn').onclick=()=>openRegions($('#regions').hidden);
$('#regionsClose').onclick=()=>openRegions(false);
$('#mapEmptyBtn').onclick=()=>openRegions(true);
matchMedia('(prefers-color-scheme: dark)').addEventListener('change',()=>{if(map)map.setStyle(style(installedKey),{diff:false})});

// ---------------- coverage: shade what isn't downloaded, and say so ----------------
const WORLD=[[-180,-85],[180,-85],[180,85],[-180,85],[-180,-85]];
function installedOutlines(){return (outlines?.features||[]).filter(f=>info?.installed[f.properties.code])}
function maskData(){
 const holes=installedOutlines().flatMap(f=>f.geometry.coordinates.map(p=>p[0]));
 return {type:'Feature',properties:{},geometry:{type:'Polygon',coordinates:[WORLD,...holes]}};
}
function edgeData(){return {type:'FeatureCollection',features:installedOutlines()}}
function updateOverlays(){
 if(!map||!outlines)return;
 map.getSource('cover-mask')?.setData(maskData());map.getSource('cover-edge')?.setData(edgeData());
}
function addOverlays(){
 const d=dark();
 if(!map.getSource('cover-mask')){
  map.addSource('cover-mask',{type:'geojson',data:outlines?maskData():{type:'FeatureCollection',features:[]}});
  map.addSource('cover-edge',{type:'geojson',data:outlines?edgeData():{type:'FeatureCollection',features:[]}});
  map.addLayer({id:'cover-mask',type:'fill',source:'cover-mask',paint:{'fill-color':d?'#000':'#2b2d29','fill-opacity':d?.45:.28}});
  map.addLayer({id:'cover-edge',type:'line',source:'cover-edge',paint:{'line-color':d?'#7cc59e':'#2f6f4f','line-width':1.5,'line-opacity':.75}});
 }
 addPinLayers();
 addMeasureLayers();
}
function inRing(x,y,r){let c=false;for(let i=0,j=r.length-1;i<r.length;j=i++){const [xi,yi]=r[i],[xj,yj]=r[j];if((yi>y)!==(yj>y)&&x<(xj-xi)*(y-yi)/(yj-yi)+xi)c=!c}return c}
function stateAt(lng,lat){return (outlines?.features||[]).find(f=>f.geometry.coordinates.some(p=>inRing(lng,lat,p[0])))?.properties||null}
const coverHint=document.createElement('div');coverHint.className='coverhint';coverHint.hidden=true;$('#mapPane').appendChild(coverHint);
function updateHint(){
 if(!map||!outlines||!info||map.getZoom()<7){coverHint.hidden=true;return}
 const c=map.getCenter(),st=stateAt(c.lng,c.lat);
 if(st&&info.installed[st.code]){coverHint.hidden=true;return}
 if(st){
  const e=(info.catalog?.states||[]).find(s=>s.code===st.code);
  coverHint.innerHTML=`<span>${esc(st.name)} isn’t downloaded, so there’s no detail here.</span><button type="button">Download ${esc(st.name)}${e?` (${gb(e.bytes)})`:''}</button>`;
  coverHint.querySelector('button').onclick=()=>{selected.add(st.code);openRegions(true)};
 }else coverHint.innerHTML='<span>This area isn’t covered. Offline maps are available for US states.</span>';
 coverHint.hidden=false;
}

// ---------------- pins ----------------
// Drawn as a map layer (not DOM markers) so nearby pins group into a numbered bubble when zoomed out.
const KINDS={meeting:['Meeting point','#2f6fd0'],water:['Water','#1b9ad6'],shelter:['Shelter','#2f8f4f'],supplies:['Supplies / cache','#8d6e3f'],
 medical:['Medical','#c0392b'],danger:['Danger','#e8590c'],other:['Other','#6a6d66']};
let pins=[],placing=false,pinsLoaded=false,popup=null,drag=null;   // placing: false, 'pin' or 'me'
function newId(){return crypto.randomUUID?.()||Date.now().toString(36)+Math.random().toString(36).slice(2)}

// ---------------- My location ----------------
// Not a pin: one spot, saved on its own (location.json), drawn as a blue dot above the pins, never grouped.
// On a computer it's set by hand, since computers have no GPS and Wi-Fi location needs internet. On the phone it's the
// live GPS while the app is open (the app writes location.json and calls stillhereGPS), and can't be set or moved.
// "Hospitals near me" searches start from it, and pins and search results show how far they are from it.
const GPS=!!window.stillhereHasGPS;
let me=null,gps=null;   // gps: 'on', 'waiting' (me is the last fix, if any) or 'denied'
function takeMe(o){
 gps=o?.gps||null;
 me=o&&typeof o.lng==='number'?{lng:o.lng,lat:o.lat,...(o.at?{at:o.at,accuracy:o.accuracy}:{})}:null;
}
async function loadMe(){takeMe(await fetch('/api/location').then(r=>r.json()).catch(()=>null));refreshPins();renderPinList();paintMeChip()}
if(GPS)window.stillhereGPS=o=>{
 const prev=me,was=gps;takeMe(o);refreshPins();
 if(follow!=='off'&&me&&map)map.easeTo({center:[me.lng,me.lat],duration:600});
 paintArrows();
 // The pin list shows distances; redraw it only when they'd visibly change.
 if(was!==gps||!prev!==!me||(prev&&me&&geo.distance([prev.lng,prev.lat],[me.lng,me.lat])>25))renderPinList();
};
// ---------------- compass (phone) ----------------
// Which way the phone points (degrees from true north) and the magnetic declination here, sent by the iPhone app.
// Drawn as a cone on the blue dot, turns the map in heading-up mode, and points arrows at places from where you stand.
let hdg=null,decl=null,follow='off';   // follow: 'off', 'me' (keep My location centered) or 'heading' (and turn the map with you)
if(GPS)window.stillhereHeading=o=>{
 hdg=o.h;if(o.decl!=null)decl=o.decl;
 map?.getSource('me')?.setData(meData());
 if(follow==='heading'&&map)map.jumpTo({bearing:hdg,...(me?{center:[me.lng,me.lat]}:{})});
 paintArrows();
};
// An arrow toward a place, turned as the phone turns (paintArrows). Empty on a computer, which has no compass.
function arrowTo(lng,lat){return GPS?`<span class="arw" data-lng="${lng}" data-lat="${lat}" aria-hidden="true">↑</span>`:''}
let arrowFrame=0;
function paintArrows(){
 if(arrowFrame)return;
 arrowFrame=requestAnimationFrame(()=>{
  arrowFrame=0;
  for(const a of document.querySelectorAll('.arw')){
   const ok=me&&hdg!=null;a.style.visibility=ok?'visible':'hidden';
   if(ok)a.style.transform=`rotate(${Math.round(geo.bearing([me.lng,me.lat],[+a.dataset.lng,+a.dataset.lat])-hdg)}deg)`;
  }
  for(const d of document.querySelectorAll('.dto'))d.textContent=fromMe(+d.dataset.lng,+d.dataset.lat);
 });
}
// The location button (phone only): first tap keeps you centered, second also turns the map the way you face.
const locBtn=document.createElement('button');locBtn.type='button';locBtn.className='locbtn';locBtn.dataset.mode='off';
locBtn.title='Follow my location';locBtn.setAttribute('aria-label','Follow my location');
locBtn.innerHTML='<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M20.5 3.5 3.5 10.6l7.1 2.8 2.8 7.1z" stroke-linejoin="round"/></svg>';
function setFollow(m,move=true){
 if(m!=='off'&&!me){toast(gps==='denied'?'Location is off for Stillhere. Turn it on in Settings, Privacy & Security, Location Services.':'Waiting for a GPS fix. Outdoors with a clear sky it comes faster.');m='off'}
 follow=m;locBtn.dataset.mode=m;
 locBtn.title=m==='me'?'Turn the map the way you face':m==='heading'?'Back to north up':'Follow my location';
 if(m==='off'||!move)return;
 userMoved=true;
 map.easeTo({center:[me.lng,me.lat],zoom:Math.max(map.getZoom(),15),bearing:m==='heading'&&hdg!=null?hdg:0,duration:700});
}
// Going to a place stops following, or the next GPS fix or heading would pull the map back.
function unfollow(){if(follow!=='off')setFollow('off',false)}
locBtn.onclick=()=>setFollow(follow==='off'?'me':follow==='me'&&hdg!=null?'heading':'me');
function bindCompass(){
 if(!GPS)return;
 map.addControl({onAdd(){const d=document.createElement('div');d.className='maplibregl-ctrl maplibregl-ctrl-group';d.appendChild(locBtn);return d},onRemove(){}},'top-right');
 // Moving the map yourself stops following; turning it yourself (or tapping the compass) stops heading-up.
 map.on('dragstart',e=>{if(e.originalEvent&&follow!=='off')setFollow('off')});
 map.on('rotatestart',e=>{if(e.originalEvent&&follow==='heading')setFollow('me',false)});
 map.getContainer().querySelector('.maplibregl-ctrl-compass')?.addEventListener('click',()=>{if(follow==='heading')setFollow('me',false)},true);
}
function ago(t){const m=Math.round((Date.now()/1000-t)/60);return m<1?'just now':m<60?`${m} min ago`:m<1440?`${Math.round(m/60)} h ago`:`${Math.round(m/1440)} days ago`}
function saveMe(){
 fetch('/api/location',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify(me?{lng:me.lng,lat:me.lat}:null)})
  .catch(e=>console.warn('Could not save your location',e));
 refreshPins();renderPinList();paintMeChip();
}
function setMeAt(lng,lat){
 const prev=me;me={lng:+lng.toFixed(6),lat:+lat.toFixed(6)};saveMe();
 toast(prev?'Moved your location.':'Saved as your location. Searches like “hospitals near me” start here.',prev?()=>{me=prev;saveMe()}:null);
}
function clearMe(){const prev=me;me=null;saveMe();toast('Cleared your location.',()=>{me=prev;saveMe()})}
// While no location is set, a chip above the map offers to set one. It can be hidden for good (this computer).
let meChipHidden=false;try{meChipHidden=localStorage.getItem('meChipHidden')==='1'}catch{}
function paintMeChip(){$('#meChip').hidden=GPS||!!me||meChipHidden}
$('#meChipX').onclick=()=>{meChipHidden=true;try{localStorage.setItem('meChipHidden','1')}catch{};if(placing==='me')setPlacing(false);paintMeChip()};
function goToMe(){if(!me)return;userMoved=true;map.flyTo({center:[me.lng,me.lat],zoom:Math.max(map.getZoom(),13)});map.once('moveend',openMe)}
function openMe(){
 if(!me)return;popup?.remove();
 const box=document.createElement('div');box.className='spop mepop';
 const sub=!GPS?'“Near me” searches start here. Drag the dot to move it.'
  :gps==='on'?`From GPS${me.accuracy?`, within about ${me.accuracy} m`:''}. “Near me” searches start here.`
  :`Last GPS fix, ${me.at?ago(me.at):'a while ago'}. Waiting for a new one.`;
 box.innerHTML=`<b>My location</b><span class="sub">${esc(sub)}</span><div class="ll">${esc(fmtCoord(me.lat,me.lng))}</div>`+
  '<button type="button" data-a="copy">Copy</button>'+(GPS?'':'<button type="button" data-a="move">Move</button><button type="button" data-a="clear">Clear</button>');
 popup=new maplibregl.Popup({offset:12,maxWidth:'260px'}).setLngLat([me.lng,me.lat]).setDOMContent(box).addTo(map);
 box.querySelector('[data-a=copy]').onclick=()=>{popup.remove();copyText(fmtCoord(me.lat,me.lng))};
 if(GPS)return;
 box.querySelector('[data-a=move]').onclick=()=>{popup.remove();setPlacing('me')};
 box.querySelector('[data-a=clear]').onclick=()=>{popup.remove();clearMe()};
}
$('#meBtn').onclick=()=>{if(!map){openRegions(true);return}$('#pinsPanel').hidden=true;setPlacing(placing==='me'?false:'me')};
function fromMe(lng,lat){   // "2.3 mi NE" from My location, or ''
 if(!me)return '';
 const m=geo.distance([me.lng,me.lat],[lng,lat]),mi=m/1609.344;
 if(m<30)return 'here';
 const d=mi<0.1?`${Math.round(m*3.28084/10)*10} ft`:`${mi<10?mi.toFixed(1):Math.round(mi)} mi`;
 return `${d} ${geo.compass(geo.bearing([me.lng,me.lat],[lng,lat]))}`;
}

function loadPins(){   // one fetch; later callers wait on the same one
 if(!pinsLoaded)pinsLoaded=fetch('/api/pins').then(r=>r.json()).catch(()=>[]).then(d=>{pins=d;refreshPins();renderPinList()});
 return pinsLoaded;
}
function savePins(){
 fetch('/api/pins',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify(pins.filter(p=>!p._new).map(({_new,...p})=>p))})
  .catch(e=>console.warn('Could not save pins',e));
 renderPinList();
}
function pinData(){return {type:'FeatureCollection',features:pins.map(p=>({type:'Feature',properties:{id:p.id,label:p.label||'',kind:KINDS[p.kind]?p.kind:'other'},geometry:{type:'Point',coordinates:[p.lng,p.lat]}}))}}
function meData(){return {type:'FeatureCollection',features:me?[{type:'Feature',properties:{stale:GPS&&gps!=='on',...(hdg!=null?{hdg}:{})},geometry:{type:'Point',coordinates:[me.lng,me.lat]}}]:[]}}
function refreshPins(){map?.getSource('pins')?.setData(pinData());map?.getSource('me')?.setData(meData())}
function pinImage(color){
 const r=2,w=26,h=34,c=document.createElement('canvas');c.width=w*r;c.height=h*r;
 const g=c.getContext('2d');g.scale(r,r);
 g.beginPath();g.moveTo(13,32);g.bezierCurveTo(10,27,2,20,2,13);g.arc(13,13,11,Math.PI,0);g.bezierCurveTo(24,20,16,27,13,32);g.closePath();
 g.shadowColor='rgba(0,0,0,.35)';g.shadowBlur=3;g.shadowOffsetY=1;g.fillStyle=color;g.fill();
 g.shadowColor='transparent';g.lineWidth=2;g.strokeStyle='#fff';g.stroke();
 g.beginPath();g.arc(13,13,4,0,2*Math.PI);g.fillStyle='#fff';g.fill();
 return {img:{width:w*r,height:h*r,data:g.getImageData(0,0,w*r,h*r).data},r};
}
function coneImage(){   // the heading cone behind the blue dot: a wedge pointing up that fades out
 const r=2,s=96,c=document.createElement('canvas');c.width=c.height=s*r;
 const g=c.getContext('2d');g.scale(r,r);
 const grad=g.createRadialGradient(s/2,s/2,4,s/2,s/2,s/2);grad.addColorStop(0,'rgba(47,111,208,.55)');grad.addColorStop(1,'rgba(47,111,208,0)');
 g.beginPath();g.moveTo(s/2,s/2);g.arc(s/2,s/2,s/2,-Math.PI/2-.5,-Math.PI/2+.5);g.closePath();g.fillStyle=grad;g.fill();
 return {width:s*r,height:s*r,data:g.getImageData(0,0,s*r,s*r).data};
}
function addPinLayers(){
 if(map.getSource('pins'))return;
 const d=dark(),accent=d?'#3f8a63':'#2f6f4f';
 for(const [k,[,color]] of Object.entries(KINDS)){const {img,r}=pinImage(color);map.addImage('pin-'+k,img,{pixelRatio:r})}
 // Every result of a "near me" search, as dots (see showResultDots). Under the pins, so a saved pin stays on top.
 map.addSource('results',{type:'geojson',data:resultData()});
 map.addLayer({id:'results',type:'circle',source:'results',
  paint:{'circle-radius':7,'circle-color':'#c0392b','circle-stroke-width':2,'circle-stroke-color':'#fff'}});
 map.addLayer({id:'result-names',type:'symbol',source:'results',minzoom:12,
  layout:{'text-field':['get','name'],'text-font':['Noto Sans Medium'],'text-size':13,'text-anchor':'top','text-offset':[0,.7],'text-max-width':10,'text-optional':true},
  paint:{'text-color':d?'#f1b0a8':'#a02c20','text-halo-color':d?'#151714':'#fff','text-halo-width':1.6}});
 map.addSource('pins',{type:'geojson',data:pinData(),cluster:true,clusterRadius:36,clusterMaxZoom:12});
 map.addLayer({id:'pin-clusters',type:'circle',source:'pins',filter:['has','point_count'],
  paint:{'circle-color':accent,'circle-radius':['step',['get','point_count'],17,10,21,50,25],'circle-stroke-width':2,'circle-stroke-color':'#fff'}});
 map.addLayer({id:'pin-count',type:'symbol',source:'pins',filter:['has','point_count'],
  layout:{'text-field':['get','point_count_abbreviated'],'text-font':['Noto Sans Medium'],'text-size':14,'text-allow-overlap':true},paint:{'text-color':'#fff'}});
 map.addLayer({id:'pins',type:'symbol',source:'pins',filter:['!',['has','point_count']],
  layout:{'icon-image':['concat','pin-',['get','kind']],'icon-anchor':'bottom','icon-allow-overlap':true,'icon-size':1.25,
   'text-field':['get','label'],'text-font':['Noto Sans Medium'],'text-size':14,'text-anchor':'top','text-offset':[0,.25],'text-max-width':12,'text-optional':true},
  paint:{'text-color':d?'#e7e8e3':'#1d1f1c','text-halo-color':d?'#151714':'#fff','text-halo-width':1.6}});
 map.addSource('me',{type:'geojson',data:meData()});   // after the pins, so it draws on top
 if(!map.hasImage('me-cone'))map.addImage('me-cone',coneImage(),{pixelRatio:2});
 map.addLayer({id:'me-cone',type:'symbol',source:'me',filter:['has','hdg'],
  layout:{'icon-image':'me-cone','icon-rotate':['get','hdg'],'icon-rotation-alignment':'map','icon-allow-overlap':true,'icon-ignore-placement':true}});
 map.addLayer({id:'me-halo',type:'circle',source:'me',paint:{'circle-radius':18,'circle-color':['case',['get','stale'],'#8a8f98','#2f6fd0'],'circle-opacity':.2}});
 map.addLayer({id:'me-dot',type:'circle',source:'me',paint:{'circle-radius':8,'circle-color':['case',['get','stale'],'#8a8f98','#2f6fd0'],'circle-stroke-width':3,'circle-stroke-color':'#fff'}});
}
function bindPinEvents(){
 const cv=map.getCanvas();
 const onMe=pt=>map.getLayer('me-dot')&&map.queryRenderedFeatures(pt,{layers:['me-dot']}).length>0;   // the dot wins over a pin under it
 for(const id of ['pins','pin-clusters','me-dot','results']){
  map.on('mouseenter',id,()=>{if(!drag&&!placing&&!measuring)cv.style.cursor='pointer'});
  map.on('mouseleave',id,()=>{if(!drag&&!placing&&!measuring)cv.style.cursor=''});
 }
 map.on('click','pin-clusters',async e=>{
  if(placing||measuring)return;const f=e.features[0];
  // Frame the pins inside the bubble; zooming to the "expansion zoom" can leave them still grouped.
  const leaves=await map.getSource('pins').getClusterLeaves(f.properties.cluster_id,Infinity);
  const b=new maplibregl.LngLatBounds();leaves.forEach(l=>b.extend(l.geometry.coordinates));
  const cam=map.cameraForBounds(b,{padding:90,maxZoom:16});
  userMoved=true;map.easeTo({...cam,zoom:Math.max(cam.zoom,13)});   // pins stop grouping above zoom 12
 });
 map.on('click','me-dot',e=>{if(placing||measuring||drag?.moved)return;openMe()});
 map.on('click','results',e=>{if(placing||measuring||onMe(e.point))return;const r=resultDots[e.features[0].properties.i];if(r)pick(r)});
 map.on('click','pins',e=>{if(placing||measuring||onMe(e.point))return;const p=pins.find(x=>x.id===e.features[0].properties.id);if(p)editPin(p)});
 // Drag a pin to move it; the move can be undone from the notice instead of confirming first.
 map.on('mousedown','pins',e=>{
  if(placing||measuring||e.originalEvent.button!==0||onMe(e.point))return;
  const p=pins.find(x=>x.id===e.features[0].properties.id);if(!p)return;
  e.preventDefault();drag={p,start:e.point,from:[p.lng,p.lat],moved:false};
 });
 map.on('mousedown','me-dot',e=>{
  if(GPS||placing||measuring||e.originalEvent.button!==0||!me)return;
  e.preventDefault();drag={p:me,me:true,start:e.point,from:[me.lng,me.lat],moved:false};
 });
 map.on('mousemove',e=>{
  if(!drag)return;
  if(!drag.moved){if(Math.hypot(e.point.x-drag.start.x,e.point.y-drag.start.y)<4)return;drag.moved=true;popup?.remove();cv.style.cursor='grabbing'}
  drag.p.lng=+e.lngLat.lng.toFixed(6);drag.p.lat=+e.lngLat.lat.toFixed(6);refreshPins();
 });
 const end=()=>{
  if(!drag)return;const d=drag;drag=null;cv.style.cursor='';
  if(!d.moved||d.p._new)return;
  if(d.me){me={lng:d.p.lng,lat:d.p.lat};saveMe();toast('Moved your location.',()=>{me={lng:d.from[0],lat:d.from[1]};saveMe()});return}
  savePins();
  toast(`Moved “${d.p.label||'Untitled pin'}”.`,()=>{[d.p.lng,d.p.lat]=d.from;refreshPins();savePins()});
 };
 map.on('mouseup',end);cv.addEventListener('mouseleave',end);
}
function removePin(p){pins=pins.filter(x=>x!==p);refreshPins();savePins()}
function editPin(p){
 popup?.remove();
 const f=document.createElement('form');f.className='pinform';
 f.innerHTML=`<div class="ptitle">${p._new?'New pin':'Edit pin'}</div><input name="label" maxlength="80" placeholder="Label (e.g. Family meeting spot)">
  <select name="kind">${Object.entries(KINDS).map(([k,[n]])=>`<option value="${k}">${n}</option>`).join('')}</select>
  <textarea name="note" maxlength="1000" placeholder="Notes (optional)"></textarea>
  <div class="coords">${esc(fmtCoord(p.lat,p.lng))}</div>
  <div class="row"><button type="button" class="del">Delete</button>${p._new?'':`<button type="button" class="shr">${SHARE}</button>`}<button type="submit" class="save">Save</button></div>`;
 f.label.value=p.label;f.kind.value=KINDS[p.kind]?p.kind:'other';f.note.value=p.note||'';
 let saved=false;
 f.onsubmit=e=>{e.preventDefault();
  p.label=f.label.value.trim();p.kind=f.kind.value;p.note=f.note.value.trim();delete p._new;saved=true;
  refreshPins();savePins();
  popup.remove()};
 const shr=f.querySelector('.shr');if(shr)shr.onclick=()=>shareGPX([p],p.label||'Stillhere pin');
 f.querySelector('.del').onclick=()=>{
  const wasNew=p._new;saved=true;removePin(p);popup.remove();
  if(!wasNew)toast(`Deleted “${p.label||'Untitled pin'}”.`,()=>{pins.push(p);refreshPins();savePins()});
 };
 popup=new maplibregl.Popup({offset:[0,-43],maxWidth:'280px',closeOnClick:true}).setLngLat([p.lng,p.lat]).setDOMContent(f).addTo(map);
 // A brand-new pin that is closed without saving is discarded.
 popup.on('close',()=>{if(p._new&&!saved)removePin(p)});
 setTimeout(()=>f.label.focus(),0);
}
const toastEl=document.createElement('div');toastEl.className='maptoast';toastEl.hidden=true;toastEl.setAttribute('role','status');$('#mapPane').appendChild(toastEl);
let toastTimer=0;
function toast(msg,undo){
 toastEl.innerHTML='<span></span>'+(undo?'<button type="button">Undo</button>':'');toastEl.firstChild.textContent=msg;
 if(undo)toastEl.querySelector('button').onclick=()=>{toastEl.hidden=true;clearTimeout(toastTimer);undo()};
 toastEl.hidden=false;clearTimeout(toastTimer);toastTimer=setTimeout(()=>{toastEl.hidden=true},7000);
}
function setPlacing(on){
 if(on&&measuring)endMeasure();
 placing=on;$('#pinsBtn').classList.toggle('on',on==='pin');$('#meBtn').classList.toggle('on',on==='me');$('#meBtn').textContent=on==='me'?'Cancel':'Set location';$('#pinHint').hidden=!on;
 $('#pinHint').textContent=(on==='me'?`${TAP} the map where you are`:`${TAP} the map to place the pin`)+(TOUCH?'':' · Esc to cancel');
 if(map)map.getCanvas().style.cursor=on?'crosshair':'';
}
function renderPinList(){
 const saved=pins.filter(p=>!p._new);
 $('#pinsCount').hidden=!saved.length;$('#pinsCount').textContent=saved.length;
 const list=saved.sort((a,b)=>(a.label||'~').localeCompare(b.label||'~'));
 // My location isn't a pin or counted as one; it sits on top here so it can be found when it's off-screen.
 const meRow=me?`<div class="rrow merow"><span class="medot"></span><span class="rname"><b>My location</b></span><span class="rsize">${esc(fmtCoord(me.lat,me.lng))}</span></div>`:'';
 $('#pinsList').innerHTML=meRow+(list.map(p=>`<div class="rrow" data-id="${esc(p.id)}"><span class="pdot" style="background:${KINDS[p.kind]?.[1]||KINDS.other[1]}"></span><span class="rname">${esc(p.label||'Untitled pin')}${p.note?`<br><span class="rsize">${esc(p.note.slice(0,80))}</span>`:''}</span><span class="rsize">${fromMe(p.lng,p.lat)?arrowTo(p.lng,p.lat):''}${esc([KINDS[p.kind]?.[0]||'Other',fromMe(p.lng,p.lat)].filter(Boolean).join(' · '))}</span></div>`).join('')
  ||`<div class="rnone">No pins yet. Use “+ Add pin” and ${tap} the map.</div>`);
 paintArrows();
 const mr=$('#pinsList .merow');if(mr)mr.onclick=goToMe;
 $('#pinsList').querySelectorAll('.rrow[data-id]').forEach(r=>r.onclick=()=>{
  const p=pins.find(x=>x.id===r.dataset.id);if(!p)return;
  userMoved=true;unfollow();map.flyTo({center:[p.lng,p.lat],zoom:Math.max(map.getZoom(),14)});
  map.once('moveend',()=>editPin(p));
 });
}
let tappedAt=0;   // when a touch tap was last handled directly (see bindCoordEvents)
function onMapClick(e,direct){
 if(!direct&&TOUCH&&Date.now()-tappedAt<800)return;   // iOS's late click for a tap already handled
 if(measuring){addMeasurePoint([e.lngLat.lng,e.lngLat.lat]);return}
 if(!placing)return;
 const mode=placing;setPlacing(false);
 if(mode==='me'){setMeAt(e.lngLat.lng,e.lngLat.lat);return}
 const p={id:newId(),lng:+e.lngLat.lng.toFixed(6),lat:+e.lngLat.lat.toFixed(6),label:'',kind:'other',note:'',_new:true};
 pins.push(p);refreshPins();editPin(p);
}
$('#addPinBtn').onclick=()=>{if(!map){openRegions(true);return}$('#pinsPanel').hidden=true;setPlacing(placing==='pin'?false:'pin')};
$('#pinsBtn').onclick=()=>{if(!map)return;if(placing==='pin'){setPlacing(false);return}const open=$('#pinsPanel').hidden;$('#pinsPanel').hidden=!open;$('#regions').hidden=true;if(open)renderPinList()};
$('#pinsClose').onclick=()=>{$('#pinsPanel').hidden=true};

// ---------------- sharing pins as GPX ----------------
// On the phone, Share opens the share sheet (AirDrop, Messages, Files) and a .gpx file sent to the phone opens here.
// On a computer it's a file to save. Import adds a file's waypoints as pins, skipping ones already here.
const PHONE_SHARE=!!window.webkit?.messageHandlers?.shareFile;
const SHARE='Share';   // on a computer, Share saves a .gpx file to send on
function shareGPX(list,title){
 if(!list.length){toast('No pins to share yet.');return}
 const name=(title.replace(/[\\/:*?"<>|\u0000-\u001f]+/g,' ').trim().slice(0,60)||'Stillhere pins')+'.gpx';
 const text=toGPX(list,KINDS,title);
 if(PHONE_SHARE){window.webkit.messageHandlers.shareFile.postMessage({name,text});return}
 const a=document.createElement('a');a.href=URL.createObjectURL(new Blob([text],{type:'application/gpx+xml'}));a.download=name;
 document.body.appendChild(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(a.href),60000);
}
$('#pinsShare').onclick=()=>shareGPX(pins.filter(p=>!p._new),'Stillhere pins');
$('#pinsImport').onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();$('#gpxFile').click()}};   // it's a label, so a tap or click opens the picker by itself
$('#gpxFile').onchange=async e=>{const f=e.target.files[0];e.target.value='';if(f)importGPX(await f.text())};
async function importGPX(text){
 let got;
 try{got=fromGPX(text,KINDS)}catch(e){toast(e.message||'That file isn’t GPX.');return}
 if(!got.length){toast('No waypoints in that file. Stillhere imports waypoints, not tracks or routes.');return}
 await loadPins();
 const ids=new Set(pins.map(p=>p.id));
 const same=(a,b)=>Math.abs(a.lat-b.lat)<2e-5&&Math.abs(a.lng-b.lng)<2e-5&&(a.label||'')===(b.label||'');
 const added=[];
 for(const g of got){
  if((g.id&&ids.has(g.id))||pins.some(p=>same(p,g)))continue;
  const p={...g,id:g.id||newId()};ids.add(p.id);added.push(p);
 }
 const skipped=got.length-added.length;
 if(!added.length){toast(skipped===1?'That pin is already here.':skipped===2?'Both pins are already here.':`All ${skipped} pins are already here.`);return}
 pins.push(...added);refreshPins();savePins();renderPinList();
 const n=x=>x===1?'1 pin':`${x} pins`;
 toast(`Added ${n(added.length)}${skipped?` (${n(skipped)} already here)`:''}.`,()=>{pins=pins.filter(p=>!added.includes(p));refreshPins();savePins();renderPinList()});
 if(map){
  userMoved=true;unfollow();
  if(added.length===1)map.flyTo({center:[added[0].lng,added[0].lat],zoom:Math.max(map.getZoom(),14)});
  else map.fitBounds([[Math.min(...added.map(p=>p.lng)),Math.min(...added.map(p=>p.lat))],[Math.max(...added.map(p=>p.lng)),Math.max(...added.map(p=>p.lat))]],{padding:{top:90,bottom:90,left:50,right:110},maxZoom:15});
 }
}
// The iPhone app hands over a .gpx file opened from AirDrop, Messages or Files.
window.stillhereImportGPX=async text=>{showView('map');await load();if(map)await mapReady;importGPX(text)};
document.addEventListener('keydown',e=>{if(e.key==='Escape'&&placing)setPlacing(false)});

// ---------------- coordinates: live readout, right-click a spot to copy it ----------------
const FORMATS={dd:['DD','Decimal degrees',geo.fmtDD],dms:['DMS','Degrees, minutes, seconds',geo.fmtDMS],
 usng:['USNG','US National Grid (search and rescue)',geo.fmtUSNG],utm:['UTM','UTM',geo.fmtUTM]};
let coordFmt='dd';try{coordFmt=localStorage.getItem('coordFmt')||'dd'}catch{}
if(!FORMATS[coordFmt])coordFmt='dd';
function fmtCoord(lat,lng,f=coordFmt){return FORMATS[f][2](lat,lng)}
const readout=document.createElement('button');readout.type='button';readout.className='coordread';
readout.title='Position under the cursor (or the map center). Click to switch format. Right-click the map to copy a spot.';
let readoutAt=null;   // cursor position, or null for the map center
function paintReadout(){
 if(!map)return;const c=readoutAt||map.getCenter();
 readout.innerHTML=`<span class="k">${FORMATS[coordFmt][0]}</span>${esc(fmtCoord(c.lat,c.lng))}`;
}
readout.onclick=()=>{
 const ks=Object.keys(FORMATS);coordFmt=ks[(ks.indexOf(coordFmt)+1)%ks.length];
 try{localStorage.setItem('coordFmt',coordFmt)}catch{}
 paintReadout();
};
const readoutControl={onAdd(){const d=document.createElement('div');d.className='maplibregl-ctrl';d.appendChild(readout);return d},onRemove(){}};
function bindCoordEvents(){
 // The readout and the measuring line follow the cursor. Touch screens have no cursor (the readout shows the map center),
 // and iOS sends a mouse move before each tap's click: if the page changes then, it takes the tap for a hover and
 // drops the click, which broke Measure on the phone.
 map.on('mousemove',e=>{if(TOUCH)return;readoutAt=e.lngLat;paintReadout();if(measuring){mHover=[e.lngLat.lng,e.lngLat.lat];paintMeasure()}});
 map.getCanvas().addEventListener('mouseleave',()=>{readoutAt=null;paintReadout();if(measuring){mHover=null;paintMeasure()}});
 map.on('move',()=>{if(!readoutAt)paintReadout()});
 map.on('contextmenu',e=>{if(!measuring&&!placing)openSpotMenu(e.lngLat)});
 // Touch screens have no right-click: press and hold a spot for the same menu.
 let hold=null;
 const unhold=()=>{clearTimeout(hold?.t);hold=null};
 map.on('touchstart',e=>{unhold();if(e.points.length!==1||measuring||placing)return;
  const at=e.point,ll=e.lngLat;hold={at,t:setTimeout(()=>{hold=null;openSpotMenu(ll)},550)}});
 map.on('touchmove',e=>{if(hold&&(e.points.length!==1||Math.hypot(e.point.x-hold.at.x,e.point.y-hold.at.y)>8))unhold()});
 map.on('touchend',unhold);map.on('touchcancel',unhold);map.on('movestart',e=>{if(e.originalEvent)unhold()});
 // While measuring or placing, a tap counts as soon as the finger lifts. iOS only sometimes turns a tap into a click
 // (it drops it when anything on the page changed since the last tap), so measure points went missing on the phone.
 let tap=null;
 map.on('touchstart',e=>{tap=e.points.length===1&&(measuring||placing)?{at:e.point,t:Date.now()}:null});
 map.on('touchmove',e=>{if(tap&&(e.points.length!==1||Math.hypot(e.point.x-tap.at.x,e.point.y-tap.at.y)>8))tap=null});
 map.on('touchend',()=>{
  const t=tap;tap=null;
  if(!t||Date.now()-t.t>500||!(measuring||placing))return;
  tappedAt=Date.now();onMapClick({lngLat:map.unproject(t.at)},true);
 });
 map.on('dblclick',e=>{if(measuring&&!TOUCH){e.preventDefault();endMeasure()}});
 paintReadout();
}
function openSpotMenu(ll){
 popup?.remove();
 const box=document.createElement('div');box.className='spotmenu';
 box.innerHTML='<div class="h">Copy this spot</div>'+Object.entries(FORMATS).map(([k,[,name]])=>
  `<button type="button" data-copy="${k}"><span class="v">${esc(fmtCoord(ll.lat,ll.lng,k))}</span><span class="n">${esc(name)}</span></button>`).join('')+
  '<div class="sep"></div><button type="button" data-a="measure">Measure from here</button><button type="button" data-a="pin">Add pin here</button>'+(GPS?'':'<button type="button" data-a="me">Set as my location</button>');
 popup=new maplibregl.Popup({closeButton:false,maxWidth:'320px',offset:6}).setLngLat(ll).setDOMContent(box).addTo(map);
 box.querySelectorAll('[data-copy]').forEach(b=>b.onclick=()=>{popup.remove();copyText(fmtCoord(ll.lat,ll.lng,b.dataset.copy))});
 box.querySelector('[data-a=measure]').onclick=()=>{popup.remove();startMeasure([ll.lng,ll.lat])};
 if(!GPS)box.querySelector('[data-a=me]').onclick=()=>{popup.remove();setMeAt(ll.lng,ll.lat)};
 box.querySelector('[data-a=pin]').onclick=()=>{
  popup.remove();
  const p={id:newId(),lng:+ll.lng.toFixed(6),lat:+ll.lat.toFixed(6),label:'',kind:'other',note:'',_new:true};
  pins.push(p);refreshPins();editPin(p);
 };
}
async function copyText(t){
 try{await navigator.clipboard.writeText(t)}
 catch{const ta=document.createElement('textarea');ta.value=t;document.body.appendChild(ta);ta.select();document.execCommand('copy');ta.remove()}
 toast(`Copied ${t}`);
}

// ---------------- measure: click points for distance and bearing ----------------
let measuring=false,mPts=[],mHover=null;
const mBar=document.createElement('div');mBar.className='measurebar';mBar.hidden=true;$('#mapPane').appendChild(mBar);
function mLine(){return measuring&&mHover&&mPts.length?[...mPts,mHover]:mPts}
function measureData(){
 const line=mLine(),f=[];
 if(line.length>1)f.push({type:'Feature',properties:{kind:'line'},geometry:{type:'LineString',coordinates:line}});
 mPts.forEach(c=>f.push({type:'Feature',properties:{kind:'pt'},geometry:{type:'Point',coordinates:c}}));
 return {type:'FeatureCollection',features:f};
}
function addMeasureLayers(){
 if(map.getSource('measure'))return;
 const ink=dark()?'#f2c94c':'#d9480f';
 map.addSource('measure',{type:'geojson',data:measureData()});
 map.addLayer({id:'measure-line',type:'line',source:'measure',filter:['==',['get','kind'],'line'],layout:{'line-cap':'round','line-join':'round'},
  paint:{'line-color':ink,'line-width':3,'line-dasharray':[2,1.5]}});
 map.addLayer({id:'measure-pts',type:'circle',source:'measure',filter:['==',['get','kind'],'pt'],
  paint:{'circle-radius':6,'circle-color':'#fff','circle-stroke-color':ink,'circle-stroke-width':2.5}});
}
function paintMeasure(){
 map?.getSource('measure')?.setData(measureData());
 if(!measuring&&!mPts.length){mBar.hidden=true;return}
 const line=mLine();let total=0;
 for(let i=1;i<line.length;i++)total+=geo.distance(line[i-1],line[i]);
 let txt;
 if(line.length<2)txt=mPts.length?`${TAP} the next point`:`${TAP} the map where you want to start`;
 else{
  const br=geo.bearing(line[line.length-2],line[line.length-1]);
  const deg=b=>String((Math.round(b)%360+360)%360).padStart(3,'0')+'°';
  txt=`<b>${geo.fmtDistance(total)}</b><span class="dot">·</span>${line.length>2?'last leg ':''}${deg(br)} ${geo.compass(br)}`+
   // The phone knows the magnetic declination here, so it gives the compass bearing too; elsewhere, a reminder.
   (decl!=null?` true<span class="dot">·</span>${deg(br-decl)} magnetic`
   :` <span class="tn" title="Bearings are from true north. A compass points to magnetic north, which differs by up to about 15° across the US; check the declination for your area.">true</span>`);
 }
 const btns=measuring
  ?`<button type="button" data-a="undo" ${mPts.length?'':'disabled'}>Undo point</button><button type="button" data-a="done" class="pri">Done</button>`
  :`<button type="button" data-a="again">Measure again</button><button type="button" data-a="clear" class="pri">Clear</button>`;
 mBar.innerHTML=`<span class="mt">${txt}</span>${btns}`;
 mBar.hidden=false;
 const on=(a,f)=>{const b=mBar.querySelector(`[data-a=${a}]`);if(b)b.onclick=f};
 on('undo',()=>{mPts.pop();paintMeasure()});on('done',endMeasure);on('clear',clearMeasure);on('again',()=>startMeasure());
}
function addMeasurePoint(pt){
 const last=mPts[mPts.length-1];
 if(last){const a=map.project(last),b=map.project(pt);if(Math.hypot(a.x-b.x,a.y-b.y)<4)return}   // the second click of a double-click
 mPts.push(pt);paintMeasure();
}
function startMeasure(first){
 if(!map){openRegions(true);return}
 setPlacing(false);popup?.remove();
 measuring=true;mPts=first?[first]:[];mHover=null;
 map.doubleClickZoom.disable();map.getCanvas().style.cursor='crosshair';$('#measureBtn').classList.add('on');
 paintMeasure();
}
function endMeasure(){
 if(!measuring)return;
 measuring=false;mHover=null;if(mPts.length<2)mPts=[];
 map.doubleClickZoom.enable();map.getCanvas().style.cursor='';$('#measureBtn').classList.remove('on');
 paintMeasure();
}
function clearMeasure(){endMeasure();mPts=[];paintMeasure()}
$('#measureBtn').onclick=()=>measuring?endMeasure():startMeasure();
document.addEventListener('keydown',e=>{
 if(!measuring||e.target.closest?.('input,textarea,select'))return;
 if(e.key==='Escape'||e.key==='Enter'){e.preventDefault();endMeasure()}
 else if(e.key==='Backspace'||e.key==='Delete'){e.preventDefault();mPts.pop();paintMeasure()}
});

// ---------------- search: places, streets and points of interest in installed states, or coordinates ----------------
// Accepts "40.2338, -111.6585", "40.2338 N 111.6585 W" and degrees-minutes-seconds like 40°14'02"N 111°39'31"W.
function parseCoords(s){
 const t=s.toUpperCase().replace(/[°º'’′"”″]/g,' ').replace(/\s+/g,' ').trim();
 const m=t.match(/^([NS])?\s*(-?\d+(?:\.\d+)?(?: \d+(?:\.\d+)?){0,2})\s*([NS])?\s*[, ]\s*([EW])?\s*(-?\d+(?:\.\d+)?(?: \d+(?:\.\d+)?){0,2})\s*([EW])?$/);
 if(!m)return null;
 const dms=v=>{const [d,mi=0,se=0]=v.split(' ').map(Number);const sg=d<0?-1:1;return sg*(Math.abs(d)+mi/60+se/3600)};
 let lat=dms(m[2]),lng=dms(m[5]);
 if((m[1]||m[3])==='S')lat=-Math.abs(lat);
 if((m[4]||m[6])==='W')lng=-Math.abs(lng);
 if(Math.abs(lat)>90&&Math.abs(lng)<=90&&!m[1]&&!m[3])[lat,lng]=[lng,lat];   // typed as lon, lat
 if(Math.abs(lat)>90||Math.abs(lng)>180)return null;
 return {lat,lng};
}
const ZOOM_FOR={City:12,Town:13,Village:14,Hamlet:14,Place:14,Neighborhood:15,District:14,County:10,River:13,Stream:14,Water:13,Lake:13,Reservoir:13,Highway:13,Road:15,Street:16,Trail:15};
const PIN_KIND=l=>/hospital|clinic|doctor|pharmacy|dentist|first aid/i.test(l)?'medical':/spring|water|lake|reservoir|river|stream/i.test(l)?'water':/camp|shelter|hut/i.test(l)?'shelter':/fuel|gas|supermarket|grocery|convenience|hardware/i.test(l)?'supplies':'other';
// "hospitals near me", "nearest gas station", "campgrounds nearby": the place words, and whether to search from My location.
const NEAR=/\b(?:(?:near|close to|around|by)\s+(?:me|here|us|my location)|nearby|near ?by|nearest|closest)\b/gi;
function nearQuery(q){const t=q.replace(NEAR,' ');return t===q?null:t.replace(/\b(?:the|a|an|to|is|where|whats?|what's|find|show)\b/gi,' ').replace(/[?!.,]/g,' ').replace(/\s+/g,' ').trim()}
let sTimer=0,sSeq=0,sItems=[],sOn=-1,sMarker=null;
const sBox=$('#mapSearch'),sList=$('#mapResults'),sClear=$('#mapClear');
// The x in the search bar: shown while there's text; clears the text, the result dots and the picked place.
function syncClear(){sClear.hidden=!sBox.value}
sClear.onmousedown=e=>e.preventDefault();   // keep the keyboard up if it already was
sClear.onclick=()=>{clearTimeout(sTimer);++sSeq;sBox.value='';syncClear();showResultDots([]);renderResults([],'');popup?.remove();sMarker?.remove();sMarker=null};
function fmt(v){return v.toFixed(5)}
let nearNote='';
// The places from the last "near me" search, drawn as dots so they stay on the map after one is picked.
let resultDots=[];
function resultData(){return {type:'FeatureCollection',features:resultDots.map((r,i)=>({type:'Feature',properties:{i,name:r.name},geometry:{type:'Point',coordinates:[r.lng,r.lat]}}))}}
function showResultDots(items){resultDots=items.filter(r=>!r.coords);map?.getSource('results')?.setData(resultData())}
// Search on a "near me" query: show them all, framed with My location, instead of jumping to the closest.
function showAllResults(){
 sList.hidden=true;sBox.blur();
 if(!map||!resultDots.length)return;
 userMoved=true;unfollow();popup?.remove();sMarker?.remove();sMarker=null;
 const pts=resultDots.map(r=>[r.lng,r.lat]);if(me)pts.push([me.lng,me.lat]);
 const lngs=pts.map(p=>p[0]),lats=pts.map(p=>p[1]);
 map.fitBounds([[Math.min(...lngs),Math.min(...lats)],[Math.max(...lngs),Math.max(...lats)]],
  {padding:{top:130,bottom:70,left:40,right:110},maxZoom:15,duration:700});
}
function renderResults(items,q){
 sItems=items;sOn=items.length?0:-1;
 if(!q){sList.hidden=true;return}
 sList.innerHTML=nearNote+(items.length?items.map((r,i)=>`<button role="option" data-i="${i}" class="${i===sOn?'on':''}">${esc(r.name)}<span class="sub">${esc(r.sub)}</span></button>`).join('')
  :`<div class="none">${map?'No matches in your downloaded states. Street addresses aren’t searchable; try the street or town name.':'Download a state to search the map.'}</div>`);
 sList.hidden=false;paintArrows();
 sList.querySelectorAll('button').forEach(b=>b.onmousedown=e=>{e.preventDefault();pick(sItems[+b.dataset.i])});
}
async function runSearch(){
 const q=sBox.value.trim(),seq=++sSeq;syncClear();
 if(!q){showResultDots([]);renderResults([],'');return}
 const items=[];const c=parseCoords(q);
 if(c)items.push({name:`Go to ${fmt(c.lat)}, ${fmt(c.lng)}`,sub:'Coordinates',lat:c.lat,lng:c.lng,label:'Coordinates',zoom:15,coords:true});
 // Grid references (US National Grid / MGRS, UTM). A grid with the zone left off uses the zone on screen.
 const g=c?null:geo.parseGrid(q,map?map.getCenter():null);
 if(g){
  const sq=g.precision>=1000?`${g.precision/1000} km square`:g.precision>1?`${g.precision} m square`:'';
  items.push({name:`Go to ${g.text}`,sub:[g.kind,sq].filter(Boolean).join(' · '),lat:g.lat,lng:g.lng,label:'Coordinates',
   zoom:g.precision>=1e5?8:g.precision>=1e4?11:g.precision>=1e3?13:g.precision>=100?15:16,coords:true,title:g.text});
 }
 nearNote='';
 if(map&&q.length>=2&&!c){
  const ctr=map.getCenter(),nq=nearQuery(q);
  let url=`/api/search?q=${encodeURIComponent(q)}&lon=${ctr.lng.toFixed(4)}&lat=${ctr.lat.toFixed(4)}`;
  if(nq!==null){
   if(!nq){renderResults([],'');return}   // just "near me" so far: nothing to search yet
   const from=me||{lng:ctr.lng,lat:ctr.lat};
   url=`/api/search?q=${encodeURIComponent(nq)}&lon=${from.lng.toFixed(5)}&lat=${from.lat.toFixed(5)}&near=1`;
   nearNote=me?`<div class="nearnote">Closest to your location${GPS&&gps!=='on'&&me.at?` (last GPS fix, ${ago(me.at)})`:''}</div>`
    :GPS?`<div class="nearnote">${gps==='denied'?'Location is off for Stillhere, so this is near the map center. Turn it on in Settings, Privacy &amp; Security, Location Services.'
     :'Waiting for a GPS fix, so this is near the map center. Outdoors with a clear sky it comes faster.'}</div>`
    :`<div class="nearnote">No location set, so this is near the map center. ${meChipHidden?`To set one, ${RCLICK} your spot on the map and choose “Set as my location”.`:'Use “Set location” at the top right of the map.'}</div>`;
  }
  const r=await fetch(url).then(r=>r.json()).catch(()=>({results:[]}));
  if(seq!==sSeq)return;   // a newer keystroke already ran
  for(const x of r.results)items.push({name:x.name,sub:[x.label,x.town||x.state,fromMe(x.lon,x.lat)].filter(Boolean).join(' · '),place:[x.label,x.town||x.state].filter(Boolean).join(' · '),lat:x.lat,lng:x.lon,label:x.label,zoom:ZOOM_FOR[x.label]||16});
 }
 showResultDots(nearQuery(q)?items:[]);
 renderResults(items,q);
}
function pick(r){
 if(!r||!map)return;
 sList.hidden=true;sBox.blur();userMoved=true;unfollow();
 map.flyTo({center:[r.lng,r.lat],zoom:Math.max(map.getZoom(),r.zoom),essential:true});
 sMarker?.remove();popup?.remove();
 const el=document.createElement('div');el.className='searchdot';
 sMarker=new maplibregl.Marker({element:el}).setLngLat([r.lng,r.lat]).addTo(map);
 const box=document.createElement('div');box.className='spop';
 const dir=GPS&&me?`<div class="dir"><span class="dto" data-lng="${r.lng}" data-lat="${r.lat}">${esc(fromMe(r.lng,r.lat))}</span></div>`:'';
 box.innerHTML=`<b>${esc(r.coords?(r.title||'Coordinates'):r.name)}</b>${r.coords?'':`<span class="sub">${esc(dir&&r.place!=null?r.place:r.sub)}</span>`}${dir}<div class="ll">${esc(fmtCoord(r.lat,r.lng))}</div><button type="button" data-a="pin">Save as pin</button><button type="button" data-a="clear">Clear</button>`;
 popup=new maplibregl.Popup({offset:14,maxWidth:'260px',closeOnClick:false}).setLngLat([r.lng,r.lat]).setDOMContent(box).addTo(map);paintArrows();
 box.querySelector('[data-a=clear]').onclick=()=>{popup.remove();sMarker?.remove();sMarker=null};
 box.querySelector('[data-a=pin]').onclick=()=>{
  popup.remove();sMarker?.remove();sMarker=null;
  const p={id:newId(),lng:+r.lng.toFixed(6),lat:+r.lat.toFixed(6),label:r.coords?'':r.name.slice(0,80),kind:PIN_KIND(r.label||''),note:''};
  pins.push(p);refreshPins();savePins();editPin(p);
 };
}
// Shortcut chips under the search bar: one tap runs a "near me" search.
const CHIPS=[['Hospitals','hospitals near me'],['Pharmacies','pharmacies near me'],['Gas','gas stations near me'],['Groceries','supermarkets near me'],
 ['Police','police near me'],['Fire stations','fire stations near me'],['Campgrounds','campgrounds near me'],['Hardware','hardware near me']];
$('#mapChips').innerHTML=CHIPS.map(([n,q])=>`<button type="button" data-q="${esc(q)}">${esc(n)}</button>`).join('');
$('#mapChips').querySelectorAll('button').forEach(b=>b.onclick=()=>{sBox.value=b.dataset.q;if(!TOUCH)sBox.focus();clearTimeout(sTimer);runSearch()});
sBox.addEventListener('input',()=>{syncClear();clearTimeout(sTimer);sTimer=setTimeout(runSearch,140)});
sBox.addEventListener('focus',()=>{if(sBox.value.trim())runSearch()});
sBox.addEventListener('blur',()=>setTimeout(()=>{sList.hidden=true},120));
sBox.addEventListener('keydown',e=>{
 if(e.key==='ArrowDown'||e.key==='ArrowUp'){
  if(!sItems.length)return;e.preventDefault();
  sOn=(sOn+(e.key==='ArrowDown'?1:-1)+sItems.length)%sItems.length;
  sList.querySelectorAll('button').forEach((b,i)=>b.classList.toggle('on',i===sOn));
  sList.querySelectorAll('button')[sOn]?.scrollIntoView({block:'nearest'});
 }else if(e.key==='Enter'){
  e.preventDefault();clearTimeout(sTimer);
  // A "near me" search shows every result; anything else goes to the highlighted (or best) match.
  const moved=sOn>0;   // picked a row with the arrow keys
  const go=()=>{if(nearQuery(sBox.value.trim())&&resultDots.length>1&&!moved)showAllResults();else if(sItems[sOn>=0?sOn:0])pick(sItems[sOn>=0?sOn:0])};
  if(sItems.length&&sList.hidden===false)go();else runSearch().then(go);
 }
 else if(e.key==='Escape'){sList.hidden=true}
});

// From the chat: an answer cited a map item (My location, a pin, or a nearby place). Fly there and show it.
async function focusPlace(p){
 await load();if(!map)return;
 await mapReady;
 await loadPins();userMoved=true;
 // The tab has just been shown, so the map is resizing, and a resize cancels a fly animation. Let it settle, then jump.
 await new Promise(r=>setTimeout(r,80));
 unfollow();map.resize();map.jumpTo({center:[p.lng,p.lat],zoom:Math.max(map.getZoom(),p.kind==='me'?13:14)});
 if(p.kind==='me'){map.flyTo({center:[p.lng,p.lat],zoom:Math.max(map.getZoom(),13),essential:true});map.once('moveend',openMe);return}
 const pin=p.kind==='pin'&&pins.find(x=>x.id===p.pin);
 if(pin){map.flyTo({center:[pin.lng,pin.lat],zoom:Math.max(map.getZoom(),14),essential:true});map.once('moveend',()=>editPin(pin));return}
 pick({name:p.name,sub:p.sub||'',lng:p.lng,lat:p.lat,label:'',zoom:15});   // a place, or a pin since moved or deleted
}
window.offgridMap={show(){load().then(()=>map&&map.resize())},focus:focusPlace,get map(){return map}};
// The page may have opened straight onto the map (refresh on #map) before this module loaded.
if(!document.getElementById('mapView').hidden)window.offgridMap.show();
