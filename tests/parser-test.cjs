const fs=require('fs'),vm=require('vm'),assert=require('assert');
const ctx={};vm.createContext(ctx);vm.runInContext(fs.readFileSync('vendor/marked/marked.umd.js','utf8'),ctx);vm.runInContext(fs.readFileSync('Sources/render.js','utf8'),ctx);
const render=s=>ctx.renderMarkdown(s);
const sample=render(fs.readFileSync('tests/Reading sample.md','utf8'));
assert(sample.includes('<table>'));assert(sample.includes('日本語'));assert(sample.includes('<blockquote>'));assert(sample.includes('<pre><code'));assert(!/<(script|img|iframe)\b/i.test(sample));
for(const s of ['javascript:alert(1)','JaVaScRiPt:alert(1)','data:text/html,test','file:///etc/passwd','//example.com','ftp://example.com','vbscript:test','javascript&#58;alert(1)'])assert(!render(`[bad](${s})`).includes('<a '),s);
for(const s of ['<script>alert(1)</script>','<svg onload="alert(1)"></svg>','<style>@import url(https://example.com)</style>','<meta http-equiv="refresh" content="0;url=https://example.com">','<a href="javascript:alert(1)">hi</a>'])assert(!/<(script|svg|style|meta|a)\b/i.test(render(s)),s);
// After a raw code, pre, kbd or script tag, later tags must still show as text.
const allowed=/^<\/?(p|h1|h2|ul|ol|li|table|thead|tbody|tr|th|td|strong|em|del|code|pre|blockquote|br|hr|input|a|span)(?=[ >])[^>]*>$/;
for(const open of ['code','pre','kbd','script'])for(const bad of ['<style/x>','<img/src=x>','<svg/onload=y>','<b/z>','<a/href=x>','<iframe/src=x>'])
  for(const s of [`x <${open}> ${bad}`,`# <${open}> ${bad}`,`- <${open}> ${bad}`,`<${open}>**b** ${bad}</${open}>`,`| a |\n| - |\n| <${open}> ${bad} |`]){
    const html=render(s);assert(html.includes(bad.replace('<','&lt;').replace('>','&gt;')),s+' => '+html);
    for(const tag of html.match(/<[^>]*>/g)||[])assert(allowed.test(tag)&&tag!=='<a/href=x>',s+' => '+tag);
  }
assert(render('x &copy; & y &lt;b&gt;').includes('x &copy; &amp; y &lt;b&gt;'));
assert(render('x <code> a & b &amp; c').includes('a &amp; b &amp; c'));
assert(render('[safe](https://example.com)').includes('href="https://example.com"'));
assert(!render('![remote](https://example.com/pixel)').includes('<img'));
console.log('PASS: GFM tables, Unicode, blockquotes, fenced code, escaped HTML, image omission, safe web links, eight unsafe URL variants, tags after raw code blocks.');
