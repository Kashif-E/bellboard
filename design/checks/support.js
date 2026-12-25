// Minimal local stand-in for the canvas runtime: holes, sc-for, sc-if, dc-import, state. For viewing only.
(() => {
const NS='http://www.w3.org/2000/svg';
window.DCLogic=class{constructor(p){this.props=p||{};this.state={}}setState(f){const n=typeof f==='function'?f(this.state):f;Object.assign(this.state,n);if(this._r)this._r()}forceUpdate(){this._r&&this._r()}};
const cache={};
async function load(name){if(cache[name])return cache[name];return cache[name]=(async()=>{const h=await(await fetch(name+'.dc.html')).text();return parse(h)})()}
async function parse(h){const x=h.split('<x-dc>')[1].split('</x-dc>')[0].replace(/<helmet>[\s\S]*?<\/helmet>/,'');const js=h.split('data-dc-script')[1].replace(/^[^]*?'>\n/,'').split('</script>')[0];
 const C=new Function('DCLogic',js+'\nreturn Component')(window.DCLogic);const tpl=document.createElement('template');tpl.innerHTML=x;for(const i of tpl.content.querySelectorAll('dc-import'))await load(i.getAttribute('name'));for(const m of x.matchAll(/<dc-import name="(\w+)"/g))await load(m[1]);return{C,tpl}}
const get=(p,s)=>{p=p.trim();if(p==='true')return true;if(p==='false')return false;if(/^-?[\d.]+$/.test(p))return+p;return p.split('.').reduce((o,k)=>o==null?undefined:o[k],s)};
const val=(a,s)=>{const m=a.match(/^\{\{([^}]*)\}\}$/);if(m)return get(m[1],s);return a.replace(/\{\{([^}]*)\}\}/g,(_,p)=>{const v=get(p,s);if(v===undefined)console.warn('undefined hole',p);return v??''})};
const camel=k=>k.replace(/-(\w)/g,(_,c)=>c.toUpperCase());
function draw(nodes,s,out,inst,path){let n=0;for(const e of nodes){const key=path+'/'+n++;
 if(e.nodeType===3){const t=val(e.data,s);if(t!==''&&t!=null&&t!==false)out.appendChild(document.createTextNode(t));continue}
 if(e.nodeType!==1)continue;const tag=e.localName;
 if(tag==='sc-for'){(val(e.getAttribute('list'),s)||[]).forEach((it,i)=>draw(e.childNodes,{...s,[e.getAttribute('as')]:it,$index:i},out,inst,key+':'+i));continue}
 if(tag==='sc-if'){if(val(e.getAttribute('value'),s))draw(e.childNodes,s,out,inst,key);continue}
 if(tag==='dc-import'){const p={};for(const a of e.attributes)if(a.name!=='name'&&!a.name.startsWith('hint'))p[camel(a.name)]=val(a.value,s);const box=document.createElement('div');box.style.display='contents';out.appendChild(box);inst.used.add(key);mountSync(e.getAttribute('name'),p,box,inst.kids,key);continue}
 const el=e.namespaceURI===NS?document.createElementNS(NS,e.localName):document.createElement(tag);
 for(const a of e.attributes){const v=val(a.value,s);if(a.name==='ref'){if(typeof v==='function')refs.push([v,el]);continue}if(/^on[a-z]/.test(a.name)){if(typeof v==='function')el.addEventListener(a.name==='onchange'?'input':a.name.slice(2),v);continue}if(v===undefined||v===false&&!a.name.startsWith('aria'))continue;if(a.name==='value')el.value=v;el.setAttribute(a.name,v)}
 out.appendChild(el);draw(e.childNodes,s,el,inst,key)}}
const ready={},refs=[];
function mountSync(name,props,box,kids,key){let i=kids[key];if(!i||i.name!==name){const{C}=ready[name];const c=new C(props);if(!c.props)c.props=props;i=kids[key]={name,c,kids:{},fresh:true}}const was=i.c.props;i.c.props=props;i.box=box;i.c._r=()=>{paint(i);if(!i.fresh&&i.c.componentDidUpdate)i.c.componentDidUpdate(i.c.props)};paint(i);if(i.fresh){i.fresh=false;i.c.componentDidMount&&i.c.componentDidMount()}else i.c.componentDidUpdate&&i.c.componentDidUpdate(was)}
function gone(i){for(const k in i.kids)gone(i.kids[k]);i.c._r=null;if(i.c.componentWillUnmount)i.c.componentWillUnmount()}
function paint(i){if(i.busy){i.again=true;return}i.busy=true;const at=i.c.el?i.c.el.scrollTop:null;i.used=new Set();const f=document.createDocumentFragment();const n0=refs.length;draw(ready[i.name].tpl.content.childNodes,i.c.renderVals(),f,i,'');i.box.replaceChildren(f);for(const k in i.kids)if(!i.used.has(k)){gone(i.kids[k]);delete i.kids[k]}for(const[g,e]of refs.splice(n0))g(e);if(at!=null&&i.c.el)i.c.el.scrollTop=at;i.busy=false;if(i.again){i.again=false;paint(i)}}
addEventListener('DOMContentLoaded',async()=>{const name=location.pathname.split('/').pop().replace('.dc.html','');document.body.replaceChildren();document.head.insertAdjacentHTML('beforeend','<style>'+(await(await fetch(name+'.dc.html')).text()).split('<style>')[1].split('</style>')[0]+'</style>');await load(name);for(const k in cache)ready[k]=await cache[k];const b=document.createElement('div');document.body.appendChild(b);const q=Object.fromEntries([...new URLSearchParams(location.search)].map(([k,v])=>[k,v==='true'?true:v==='false'?false:isNaN(v)?v:+v]));mountSync(name,q,b,{},'root');document.title='ready'});
})();
