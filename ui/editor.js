import {region, draw, paintMask} from './geometry.mjs';

const $ = id => document.getElementById(id);
const invoke = window.__TAURI__.core.invoke;
const canvas=$('canvas'), ctx=canvas.getContext('2d',{alpha:false});
let base=null, tool='arrow', drag=null, busy=false, history=[], marks=[];
const isWindows=/Windows/.test(navigator.userAgent);
let ocrAfterPaste=false;
const setStatus = s => $('status').textContent=s;
const pos = e => {
  const box=canvas.getBoundingClientRect();
  return {x:Math.min(canvas.width,Math.max(0,(e.clientX-box.left)*canvas.width/box.width)),
          y:Math.min(canvas.height,Math.max(0,(e.clientY-box.top)*canvas.height/box.height))};
};
const sync=()=>{
  ['copy','save','ocr'].forEach(id=>$(id).disabled=!base||busy||!!drag);
  $('undo').disabled=!history.length||busy;
  $('take').disabled=busy;
  $('size').textContent=base ? `${canvas.width} × ${canvas.height}` : '';
};
function display(preview) {
  if (!base) return;
  ctx.clearRect(0,0,canvas.width,canvas.height);ctx.drawImage(base,0,0);
  for (const m of marks) draw(ctx,m);
  if (preview) draw(ctx,preview);
}
async function load(file) {
  if (file.size>64*1024*1024) throw Error('La imagen supera 64 MB.');
  const url=URL.createObjectURL(file);
  const b=new Image();
  try {
    b.src=url;
    await b.decode();
    if(!b.naturalWidth||b.naturalWidth*b.naturalHeight>40_000_000) throw Error('La imagen supera 40 megapíxeles.');
    base=b;marks=[];history=[];canvas.width=b.naturalWidth;canvas.height=b.naturalHeight;
    canvas.hidden=false;$('empty').hidden=true;display();sync();setStatus('Imagen lista para editar');
  } finally { URL.revokeObjectURL(url); }
}
async function take(mode='area'){
  if (busy) return;
  busy=true;sync();setStatus(mode==='delay'?'Captura en 5 segundos…':'Esperando la captura…');
  let needsOcr=false;
  try {
    if (mode==='toolbar'||isWindows&&['area','ocr','window','free'].includes(mode)) {
      if(isWindows)ocrAfterPaste=mode==='ocr';
      setStatus(await invoke('native_capture',{mode}));
    } else {
      const buffer=await invoke('capture',{mode});
      await load(new Blob([new Uint8Array(buffer)],{type:'image/png'}));
      needsOcr=mode==='ocr';
    }
  } catch(e){setStatus(String(e));} finally{busy=false;sync();}
  if(needsOcr)await readText();
}
async function pasteImage(){
  if(busy)return;
  try{
    const b=await invoke('paste_image');
    await load(new Blob([new Uint8Array(b)],{type:'image/png'}));
    if(ocrAfterPaste){ocrAfterPaste=false;await readText();}
  }catch(e){setStatus(String(e));}
}
async function record(whole){
  if(busy)return;
  busy=true;sync();setStatus('Preparando grabación…');
  try{setStatus(await invoke('record',{whole}));}catch(e){setStatus(String(e));}
  finally{busy=false;sync();}
}
async function pngBytes(){
  display(); // Export committed pixels only, never the active selection preview.
  const b=await new Promise(r=>canvas.toBlob(r,'image/png'));
  if(!b||b.size>64*1024*1024)throw Error('No se pudo generar un PNG de hasta 64 MB.');
  return Array.from(new Uint8Array(await b.arrayBuffer()));
}
async function readText(){
  if(!base||busy)return;
  busy=true;sync();setStatus('Leyendo texto en este equipo…');
  try{
    $('ocr-text').value=await invoke('recognize',{data:await pngBytes()});
    $('ocr-dialog').showModal();setStatus('Texto extraído en local');
  }catch(e){setStatus(String(e));}finally{busy=false;sync();}
}
function undo(){
  if (!history.length || busy) return;
  ({base,marks}=history.pop());canvas.width=base.width;canvas.height=base.height;display();sync();setStatus('Cambio deshecho');
}
function add(mark){
  const limited=history.slice(-7);
  history=[...limited,{base,marks}]; marks=[...marks,mark]; display();sync();
}
function crop(m){
  const {x,y,w,h}=region(m.a,m.b);
  if (w<3||h<3) {display(); return;}
  history=[...history.slice(-3),{base,marks}];
  display(); const v=document.createElement('canvas');v.width=Math.floor(w);v.height=Math.floor(h);
  v.getContext('2d').drawImage(canvas,x,y,w,h,0,0,v.width,v.height);
  base=v;marks=[];canvas.width=v.width;canvas.height=v.height;display();sync();setStatus('Imagen recortada');
}
function redact(m){
  display();
  const next=document.createElement('canvas');
  next.width=canvas.width; next.height=canvas.height;
  const out=next.getContext('2d',{alpha:false});
  out.drawImage(canvas,0,0);
  if(!paintMask(out,m.a,m.b,next.width,next.height))return;
  base=next; marks=[]; history=[];
  $('ocr-text').value='';
  display();sync();setStatus('Censura aplicada al PNG. El historial de edición se ha borrado.');
}
function textAt(m){
  const d=$('text-dialog'); d.returnValue='';$('label-text').value='';d.showModal();$('label-text').focus();
  d.addEventListener('close',()=>{ if(d.returnValue==='accept'){
    const text=$('label-text').value.trim();if(text)add({...m,text});
  }},{once:true});
}
canvas.addEventListener('pointerdown',e=>{
  if (!base||busy||e.button!==0) return;
  const a=pos(e),color=$('tint').value;
  const m={kind:tool,a,b:a,color,weight:Math.max(3,Math.max(canvas.width,canvas.height)/310)};
  if(tool==='text'){textAt(m);return;}
  canvas.setPointerCapture(e.pointerId); drag={...m,points:[a]};sync();
});
canvas.addEventListener('pointermove',e=>{
  if (!drag) return;
  drag.b=pos(e); if(drag.kind==='pen')drag.points.push(drag.b); display(drag);
});
canvas.addEventListener('pointerup',e=>{
  if(!drag)return;
  const m={...drag,b:pos(e)};drag=null;
  if(m.kind==='crop')crop(m);
  else if(m.kind==='mask' && Math.abs(m.a.x-m.b.x)>=1 && Math.abs(m.a.y-m.b.y)>=1)redact(m);
  else if(m.kind!=='mask' && Math.hypot(m.b.x-m.a.x,m.b.y-m.a.y)>1)add(m);else display();
  sync();
});
canvas.addEventListener('pointercancel',()=>{drag=null;display();sync();});
for (const el of document.querySelectorAll('[data-tool]')) el.onclick=()=>{
  tool=el.dataset.tool;
  if(tool==='mask')setStatus('Arrastra sobre los datos que quieras censurar. Se borrará el historial de edición.');
  for(const b of document.querySelectorAll('[data-tool]'))b.setAttribute('aria-pressed',String(b===el));
};
$('open').onclick=()=>$('file').click();
$('file').onchange=async e=>{const f=e.target.files[0];if(f)try{await load(f);if(ocrAfterPaste){ocrAfterPaste=false;await readText();}}catch(x){setStatus(String(x));}e.target.value='';};
$('take').onclick=()=>take();$('undo').onclick=undo;
$('paste').onclick=pasteImage;$('ocr').onclick=readText;
$('ocr-copy').onclick=async()=>{try{await invoke('copy_text',{text:$('ocr-text').value});$('ocr-dialog').close();setStatus('Texto copiado');}catch(e){setStatus(String(e));}};
async function output(command){
  if (!base||busy) return;
  busy=true;sync();
  try{
    const result=await invoke(command,{data:await pngBytes()});
    setStatus(command==='copy_png'?'Copiado':result?'PNG guardado':'Guardado cancelado');
  }catch(e){setStatus(String(e));}finally{busy=false;sync();}
}
$('copy').onclick=()=>output('copy_png');$('save').onclick=()=>output('save_png');
window.__TAURI__.event.listen('tray-action',({payload})=>{
  if(payload==='record'||payload==='record-full')record(payload==='record-full');
  else if(payload==='paste')pasteImage();
  else if(payload==='redact-area')startRedaction();
  else take(payload);
}).catch(e=>setStatus(String(e)));
document.addEventListener('keydown',e=>{if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='z'&&!$('text-dialog').open){e.preventDefault();undo();}});

window.__TAURI__.event.listen("tray-notice",({payload})=>setStatus(String(payload))).catch(e=>setStatus(String(e)));

function startRedaction(){
  const mask=document.querySelector('[data-tool="mask"]');
  if(mask)mask.click();
  void take('area');
}
if(window.__INEXO_START==='redact-area')startRedaction();
