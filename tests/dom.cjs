const fs=require('fs'),assert=require('assert'),{JSDOM}=require('jsdom');
const html=fs.readFileSync(process.env.GRAN_TEST_HTML || 'index.html','utf8'),dom=new JSDOM(html,{url:'http://localhost/#calc',runScripts:'outside-only',pretendToBeVisual:true}),w=dom.window;
if(process.argv.includes('--webgl-blocked'))w.THREE={WebGLRenderer:class{constructor(){throw new Error('WebGL context unavailable')}}};
w.matchMedia=()=>({matches:false,addListener(){},addEventListener(){}});w.IntersectionObserver=class{observe(){} unobserve(){} disconnect(){}};w.ResizeObserver=class{observe(){} disconnect(){}};
w.scrollTo=()=>{};w.HTMLElement.prototype.scrollIntoView=function(){};w.HTMLCanvasElement.prototype.getContext=()=>null;
const unexpected=[];w.addEventListener('error',e=>unexpected.push(String(e.error)));w.console.error=()=>{};w.console.warn=()=>{};
for(const code of html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g)){if(code[1].trim())w.eval(code[1]);}
if(process.env.GRAN_TEST_HTML){assert.equal(typeof w.THREE?.WebGLRenderer,'function');assert.equal(typeof w.GranVisual?.create,'function');assert.equal(w.document.querySelectorAll('script[src]').length,0);}
assert.equal(w.location.hash,'','fresh open starts at hero');const d=w.document;assert.equal(d.querySelectorAll('#why-us .why-metric').length,4);assert.equal(d.querySelectorAll('#why-us .why-metric strong')[2].textContent,'80+');assert.equal(d.querySelectorAll('#why-us .why-metric strong')[3].textContent,'20+');assert(!d.querySelector('#calc > .wrap > .label .demo-tag'));
assert.equal(d.querySelectorAll('#projList .prj').length,4);
const cards=[...d.querySelectorAll('#projList .prj')];
assert(cards[0].querySelector('.nda dd').textContent.includes('Многоквартирные дома'));
assert.deepEqual(cards.map(c=>c.querySelector('.nda>div+div dd').textContent),['NDA','NDA','NDA','NDA']);
assert(cards[1].textContent.includes('Многоквартирный жилой дом с подземной автостоянкой'));
assert(cards[2].textContent.includes('со встроенно-пристроенными помещениями'));
assert(cards[3].textContent.includes('Офисный центр с подземным паркингом'));
const expected=[['71 136','74,15','3,04'],['11 570,4','—','0,3306'],['104 403,8','99,45','2,8501'],['32 817,5','89,3','0,746']];
cards.forEach((c,i)=>{assert.deepEqual([...c.querySelectorAll('.prj-overlay strong')].map(e=>e.textContent),expected[i]);assert.deepEqual([...c.querySelectorAll('.prj-overlay span')].map(e=>e.textContent),['СПП в ГНС, м²','Высота, м','Участок, га']);d.querySelector('[data-open="'+i+'"]').click();assert.match(d.querySelector('#mTitle').textContent,/^NDA · /);assert.deepEqual([...d.querySelectorAll('#modalMetrics strong')].map(e=>e.textContent),expected[i]);d.querySelector('#mClose').click()});
const areaField=d.querySelector('#cArea'),areaSlider=d.querySelector('#cAreaR');assert.equal(areaField.min,'0');
for(const [pos,area] of [[0,0],[10,17500],[20,35000],[60,217500],[100,400000]]){areaSlider.value=pos;areaSlider.dispatchEvent(new w.Event('input',{bubbles:true}));assert.equal(+areaField.value,area);areaField.dispatchEvent(new w.Event('change',{bubbles:true}));assert(Math.abs(+areaSlider.value-pos)<.02)}
areaField.value=-100;areaField.dispatchEvent(new w.Event('change',{bubbles:true}));assert.equal(+areaField.value,0);assert.equal(+areaSlider.value,0);


assert(!d.querySelector('#modal [data-modes]'));assert.equal(d.querySelectorAll('#calcStage [data-m]').length,3);
d.querySelector('[data-open="0"]').click();assert.equal(d.querySelector('#modal').hidden,false);assert(d.querySelector('#mTitle').textContent.includes('Многоквартирные дома'));d.querySelector('#mClose').click();assert(d.querySelector('#modal').hidden);
const read=()=>d.querySelector('#rTotal').textContent;
assert(/₽/.test(read()));console.log('Initial price:',read());
for(const area of [5000,12000,45000,400000]){const input=d.querySelector('#cArea');input.value=area;input.dispatchEvent(new w.Event('change',{bubbles:true}));assert(/₽/.test(read()));assert(!read().includes('NaN'));console.log('Area',area,'price',read());}
for(const id of ['cNPM','cVPM','cCIM']){d.getElementById(id).checked=false;d.getElementById(id).dispatchEvent(new w.Event('input',{bubbles:true}));}assert.equal(read(),'—');
d.getElementById('cCIM').checked=true;d.getElementById('cCIM').dispatchEvent(new w.Event('input',{bubbles:true}));assert(/₽/.test(read()));
assert(!d.querySelector('#grpNV').hidden);assert(!d.querySelector('#grpC').hidden);
assert.equal(d.querySelector('.contacts a[href^="mailto:"]').getAttribute('href'),'mailto:info@gran-agr.ru');
assert(!/@example_agr|000-00-00/.test(d.querySelector('.contacts').textContent));
for(const a of d.querySelectorAll('a[href^="#"]')){const id=a.getAttribute('href').slice(1);if(id)assert(d.getElementById(id),'missing anchor '+id)}
setTimeout(()=>{assert.deepEqual(unexpected,[]);console.log('DOM, navigation, modal VPM-only, calculator, unavailable-WebGL fallback: PASS');w.close()},700);


async function verifyLeadForm(){
  const form=d.querySelector('#leadForm'), success=d.querySelector('#okMsg');
  const status=d.querySelector('#leadStatus'), button=d.querySelector('#lfSubmit');
  const consent=d.querySelector('#lfPd'), calls=[];
  const tick=()=>new Promise(setImmediate);
  let finish;
  w.fetch=(url,options)=>{
    calls.push({url,options});
    if(calls.length===1)return Promise.reject(new Error('temporary connection failure'));
    return new Promise(resolve=>{finish=resolve});
  };
  d.querySelector('#lfContact').value='lead@example.test';
  form.dispatchEvent(new w.Event('submit',{bubbles:true,cancelable:true}));
  assert.equal(calls.length,0);
  consent.checked=true;
  consent.dispatchEvent(new w.Event('change',{bubbles:true}));
  assert.equal(button.disabled,false);
  form.dispatchEvent(new w.Event('submit',{bubbles:true,cancelable:true}));
  await tick();
  assert.equal(form.hidden,false);
  assert.equal(success.hidden,true);
  assert.match(status.textContent,/Не удалось подтвердить/);
  form.dispatchEvent(new w.Event('submit',{bubbles:true,cancelable:true}));
  assert.equal(success.hidden,true);
  assert.equal(button.disabled,true);
  assert.equal(calls[1].url,'/api/leads');
  assert.equal(calls[1].options.body.get('contact'),'lead@example.test');
  assert.equal(calls[1].options.body.get('consent'),'yes');
  const key=calls[1].options.headers['Idempotency-Key'];
  assert(key);
  assert.equal(key,calls[0].options.headers['Idempotency-Key']);
  finish({ok:true,json:async()=>({id:key})});
  await tick();
  assert.equal(form.hidden,true);
  assert.equal(success.hidden,false);
  console.log('Lead form waits for confirmation and retries with the same ID: PASS');
}
if(process.env.GRAN_TEST_HTML)verifyLeadForm().catch(error=>{console.error(error);process.exitCode=1;});
