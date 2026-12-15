import test from 'node:test';
import assert from 'node:assert/strict';
import {region, draw, maskBounds, paintMask} from '../ui/geometry.mjs';

test('selection works in both drag directions', () => {
  const a={x:33,y:60}, b={x:3,y:7}, expected={x:3,y:7,w:30,h:53};
  assert.deepEqual(region(a,b),expected);
  assert.deepEqual(region(b,a),expected);
});
test('redaction paints a filled, opaque rectangle', () => {
  const calls=[];
  const surface={
    canvas:{width:100,height:100},save(){},restore(){},fillRect(...r){ calls.push([this.fillStyle,this.globalAlpha,this.globalCompositeOperation,...r]); }
  };
  draw(surface,{kind:'mask',a:{x:50,y:80},b:{x:22,y:63},color:'#fff',weight:3});
  assert.deepEqual(calls, [['#11151b',1,'source-over',22,63,28,17]]);
});
test('crop overlay does not fill the selection', () => {
  const calls=[];
  const surface={save(){},restore(){},setLineDash(){},strokeRect(...r){calls.push(r);}};
  draw(surface,{kind:'crop',a:{x:1,y:2},b:{x:40,y:20},weight:3,color:'#81ffd0'});
  assert.deepEqual(calls,[[1,2,39,18]]);
});

test('redaction fully covers fractional pixels and stays within the image', () => {
  assert.deepEqual(maskBounds({x:4.7,y:8.1},{x:-1,y:6.9},4,8),{x:0,y:6,w:4,h:2});
});
test('a zero-area selection is not committed', () => {
  assert.equal(paintMask({}, {x:4.1,y:1}, {x:4.1,y:7}, 20, 20), false);
});
