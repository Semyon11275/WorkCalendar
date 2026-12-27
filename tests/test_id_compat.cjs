const fs = require('node:fs'), vm = require('node:vm'), crypto = require('node:crypto'), assert = require('node:assert/strict');
const src=fs.readFileSync('web/core.js','utf8');
const fn=vm.runInNewContext(src.slice(src.indexOf('function sha1Hex('),src.indexOf('function makeId('))+';sha1Hex',{TextEncoder});
for (const s of ['2026年比赛|2026-12-31','a'.repeat(55),'a'.repeat(119),'']) assert.equal(fn(s),crypto.createHash('sha1').update(s).digest('hex'));
console.log('Legacy ID compatibility passed');
