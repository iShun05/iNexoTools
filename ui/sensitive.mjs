const labels={email:'Correo electrónico',phone:'Teléfono',plate:'Matrícula'};
export function suggestions(data,width,height){
  let items;
  try { items=typeof data==='string'?JSON.parse(data):data; }catch{return [];}
  if(!Array.isArray(items))return [];
  const clamp=(n,max)=>Math.min(max,Math.max(0,n));
  return items.slice(0,200).flatMap(d=>{
    if(!d||!Object.hasOwn(labels,d.kind)||![d.x,d.y,d.w,d.h].every(Number.isFinite)||d.w<=0||d.h<=0)return [];
    const a={x:clamp(Math.floor(d.x*width),width),y:clamp(Math.floor(d.y*height),height)};
    const b={x:clamp(Math.ceil((d.x+d.w)*width),width),y:clamp(Math.ceil((d.y+d.h)*height),height)};
    return b.x>a.x&&b.y>a.y?[{kind:d.kind,label:labels[d.kind],a,b}]:[];
  });
}

// Preview receives canvas rectangles to render as numbered outlines, never changes pixels.
export function showReview(root,data,width,height,onCommit,onPreview=()=>{}){
  const boxes=suggestions(data,width,height);
  const el=(name,value)=>Object.assign(document.createElement(name),value);
  root.replaceChildren();
  root.hidden=false;
  root.append(el('p',{textContent:boxes.length
    ? 'Revisa las sugerencias y elige qué zonas tapar. La detección puede omitir datos.'
    : 'No se detectaron correos, teléfonos ni matrículas. Revisa la imagen antes de compartirla.'}));
  if(!boxes.length){onPreview([]);return;}
  const checks=boxes.map((box,i)=>{
    const label=el('label',{}), check=el('input',{type:'checkbox'});
    label.append(check,document.createTextNode(` ${i+1}. ${box.label} `));
    root.append(label);
    return check;
  });
  const button=el('button',{type:'button',textContent:'Aplicar censura',disabled:true});
  const selected=()=>boxes.filter((_,i)=>checks[i].checked);
  checks.forEach(c=>c.addEventListener('change',()=>{button.disabled=!selected().length;onPreview(boxes.map((b,i)=>({...b,number:i+1,selected:checks[i].checked})));}));
  button.addEventListener('click',()=>{
    const chosen=selected();if(!chosen.length)return;
    onPreview([]);onCommit(chosen);root.replaceChildren();root.hidden=true;
  });
  root.append(button);
  onPreview(boxes.map((b,i)=>({...b,number:i+1,selected:false})));
}
