// From flutter/: dart tool/check_qr.dart | node tool/verify_qr.cjs
const assert = require('node:assert/strict');
const decode = require('../android/app/src/main/assets/jsqr.min.js');
const input = require('node:fs').readFileSync(0,'utf8').trim().split(/\r?\n/);
assert.equal(input.length,3);
for (const line of input) {
  const {data,matrix}=JSON.parse(line);
  for(const width of [196,230,294,441]) {
    const rgba=new Uint8ClampedArray(width*width*4).fill(255);
    for(let i=0;i<width*width;i++){
      const y=Math.floor((Math.floor(i/width)+0.5)*49/width)-4;
      const x=Math.floor(((i%width)+0.5)*49/width)-4;
      if(matrix[y]?.[x]) rgba.fill(0,i*4,i*4+3);
    }
    assert.equal(decode(rgba,width,width,{inversionAttempts:'dontInvert'})?.data,data);
  }
}
console.log('QR round-trip passed at 4 widths for all 3 private address ranges.');
