import test from 'node:test';
import assert from 'node:assert/strict';
import {suggestions} from '../ui/sensitive.mjs';

test('normalizes and clamps mask coordinates without leaving fractional edges',()=>{
  const result=suggestions('[{"kind":"phone","x":0.042,"y":0.2,"w":0.3,"h":0.9}]',100,20);
  assert.deepEqual(result,[{kind:'phone',label:'Teléfono',a:{x:4,y:4},b:{x:35,y:20}}]);
});
test('rejects unknown, degenerate and non-finite boxes',()=>{
  assert.deepEqual(suggestions([{kind:'constructor',x:0,y:0,w:1,h:1},null,{kind:'email',x:NaN,y:0,w:1,h:1},{kind:'plate',x:2,y:0,w:1,h:1}],100,20),[]);
});
