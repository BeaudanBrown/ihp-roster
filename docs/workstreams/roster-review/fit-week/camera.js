const frame=document.querySelector('.roster-grid-frame'),home=frame.parentNode,rail=frame.querySelector('.roster-day-rail'),slots=frame.querySelector('.roster-slots-grid'),sc=frame.querySelector('.roster-slots-scroller');
const toggle=document.getElementById('fit-week'),view=document.getElementById('view'),surface=document.getElementById('surface');
let width,height,k,min,available,oldScroll,points=new Map();
function apply(n){k=n;surface.style.width=width*k+'px';surface.style.height=height*k+'px';view.style.height=Math.min(available,Math.ceil(height*k+1))+'px';frame.style.transform='scale('+k+')'}
function fit(){available=Math.max(1,window.innerHeight-Math.max(0,view.getBoundingClientRect().top)-8);min=Math.min(1,(view.clientWidth-1)/width,(available-1)/height);apply(min);view.scrollTo(0,0)}
function zoom(n,p=[view.clientWidth/2,view.clientHeight/2],q=p){const x=(view.scrollLeft+p[0])/k,y=(view.scrollTop+p[1])/k;apply(Math.max(min,Math.min(4,n)));view.scrollTo(x*k-q[0],y*k-q[1])}
function enter(){const r=rail.getBoundingClientRect().width,g=slots.getBoundingClientRect().width;width=r+g;height=frame.offsetHeight;oldScroll=sc.scrollLeft;sc.scrollLeft=0;surface.append(frame);view.hidden=false;frame.style.cssText='width:'+width+'px;max-width:none;grid-template-columns:'+r+'px '+g+'px';slots.style.cssText='min-width:0;width:'+g+'px';sc.style.overflow='hidden';fit()}
function exit(){home.append(frame);frame.removeAttribute('style');slots.removeAttribute('style');sc.style.removeProperty('overflow');sc.scrollLeft=oldScroll;view.hidden=true;points.clear();toggle.checked=false;toggle.focus({preventScroll:true})}
toggle.onchange=()=>toggle.checked?enter():exit();
window.addEventListener('resize',()=>{if(toggle.checked)fit()});
view.onkeydown=e=>{if(e.ctrlKey||e.metaKey||e.altKey)return;let actions={ArrowLeft:()=>view.scrollBy(-80,0),ArrowRight:()=>view.scrollBy(80,0),ArrowUp:()=>view.scrollBy(0,-80),ArrowDown:()=>view.scrollBy(0,80),'+':()=>zoom(k*1.4),'=':()=>zoom(k*1.4),'-':()=>zoom(k/1.4),Home:fit,'0':fit,'1':()=>zoom(1),Escape:exit};if(actions[e.key]){e.preventDefault();actions[e.key]()}};
const pos=e=>{let b=view.getBoundingClientRect();return [e.clientX-b.left,e.clientY-b.top]},mid=(a,b)=>[(a[0]+b[0])/2,(a[1]+b[1])/2],dist=(a,b)=>Math.hypot(a[0]-b[0],a[1]-b[1]);
view.addEventListener('wheel',e=>{if(e.metaKey)return;e.preventDefault();let dy=e.deltaY*(e.deltaMode===1?16:e.deltaMode===2?view.clientHeight:1);zoom(k*Math.exp(-dy*.002),pos(e))},{passive:false});
view.onpointerdown=e=>{if(e.button!==0)return;view.focus({preventScroll:true});view.setPointerCapture(e.pointerId);points.set(e.pointerId,pos(e))};
view.onpointermove=e=>{if(!points.has(e.pointerId))return;let old=[...points.values()],a=points.get(e.pointerId),b=pos(e);points.set(e.pointerId,b);let now=[...points.values()];if(old.length===2){let d=dist(...old);if(d>1)zoom(k*dist(...now)/d,mid(...old),mid(...now))}else if(old.length===1)view.scrollBy(a[0]-b[0],a[1]-b[1])};
view.onlostpointercapture=view.onpointerup=view.onpointercancel=e=>points.delete(e.pointerId);
