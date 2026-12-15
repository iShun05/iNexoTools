export function region(a,b){
  return {x:Math.min(a.x,b.x),y:Math.min(a.y,b.y),w:Math.abs(a.x-b.x),h:Math.abs(a.y-b.y)};
}
export function draw(c,m){
  c.save();
  c.strokeStyle=m.color;c.fillStyle=m.color;c.lineWidth=m.weight;
  c.lineCap='round';c.lineJoin='round';
  const {a,b}=m, {x,y,w,h}=region(a,b);
  if(m.kind==='crop'){
    c.strokeStyle='#81ffd0';c.setLineDash([m.weight*2,m.weight]);c.strokeRect(x,y,w,h);
  }else if(m.kind==='rect') c.strokeRect(x,y,w,h);
  else if(m.kind==='mask'){c.fillStyle='#11151b';c.fillRect(x,y,w,h);}
  else if(m.kind==='text'){
    c.font=`600 ${Math.max(16,m.weight*5)}px system-ui`;
    c.textBaseline='top';c.strokeStyle='#11151b';c.lineWidth=Math.max(2,m.weight/2);
    c.strokeText(m.text,a.x,a.y);c.fillText(m.text,a.x,a.y);
  }else if(m.kind==='pen'){
    c.beginPath();c.moveTo(a.x,a.y);for(const q of m.points)c.lineTo(q.x,q.y);c.lineTo(b.x,b.y);c.stroke();
  }else if(m.kind==='arrow'){
    const angle=Math.atan2(b.y-a.y,b.x-a.x),len=Math.min(Math.hypot(b.x-a.x,b.y-a.y)*.65,m.weight*4);
    c.beginPath();c.moveTo(a.x,a.y);c.lineTo(b.x,b.y);c.stroke();
    c.beginPath();c.moveTo(b.x,b.y);
    for(const delta of [-.5,.5])c.lineTo(b.x-len*Math.cos(angle+delta),b.y-len*Math.sin(angle+delta));
    c.closePath();c.fill();
  }
  c.restore();
}
