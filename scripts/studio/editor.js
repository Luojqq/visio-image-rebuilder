'use strict';
let paused=false, running=null, clipboard=null;
function showError(e) { $('saved').textContent=e.message; }
function persist(j) {
    const body=JSON.stringify({id:j.id,name:j.file.name,output:j.output,model:j.model});
    $('saved').textContent='正在保存…';
    j.saving=(j.saving || Promise.resolve()).then(()=>post('/save',body)).then(()=>{
        if(j===current) {
            $('saved').textContent='已自动保存';
            if($('version').closest('details').open) versions().catch(showError);
        }
    }).catch(e=>showError(Error('未保存 · '+e.message)));
}
async function recover() {
    const response=await fetch('/workspace');
    for(const data of await response.json()) {
        jobs.push({...data,file:{name:data.name},json:!data.image,history:[],redo:[],
            url:data.image?'/files/'+data.id+'/source.png':null,
            status:'已恢复',selected:data.model.nodes[0]?.id});
    }
    if(jobs.length) select(jobs[0]);
}
function travel(forward) {
    const j=current;
    const stack=forward?j.redo:j.history;
    if(!stack.length || j.busy) return;
    (forward?j.history:j.redo).push(j.model);
    j.model=stack.pop();
    j.multi=[];
    changed();
}
$('redo').onclick=()=>travel(true);
$('pause').onclick=()=>{
    paused=!paused;
    $('pause').textContent=paused?'继续队列':'暂停队列';
};
$('cancel').onclick=()=>{
    const j=current?.busy?current:running;
    if(!j) return;
    j.canceled=true;
    j.status='取消中…';
    post('/cancel',JSON.stringify({key:j.key})).catch(showError);
    refresh();
};
function tick(){
    const waiting=jobs.filter(j=>j.busy).length;
    $('progress').max=jobs.length||1;
    $('progress').value=jobs.length-waiting;
    $('timer').textContent=running?running.file.name+' · '+Math.floor((Date.now()-running.started)/1000)+' 秒 · 待完成 '+waiting:
        (waiting?'等待 '+waiting+' 项':'队列空闲');
}
setInterval(tick,500);
$('output').onchange=()=>{
    current.output=$('output').value.trim().replace(/[\\/:*?"<>|]/g,'_').slice(0,64);
    changed();
};
$('disk').onclick=async()=>{
    const {size,count}=await post('/storage','{}');
    if(confirm('工作区占用 '+(size/1048576).toFixed(1)+' MB。清理 '+count+' 项旧导出、旧快照和 ZIP？保留原图、最新快照及最近成功导出。')){
        const result=await post('/storage','{"clean":true}');
        $('saved').textContent='清理后 '+(result.size/1048576).toFixed(1)+' MB';
        if(current) await versions();
    }
};
async function versions(){
    const j=current;
    if(!j?.id) return;
    await j.saving;
    j.versions=await post('/history',JSON.stringify({id:j.id}));
    if(j!==current) return;
    $('version').replaceChildren();
    j.versions.forEach((v,i)=>$('version').add(new Option(new Date(v.timestamp).toLocaleString()+' #'+(i+1),i)));
    $('version').selectedIndex=Math.max(0,j.versions.length-2);
    compareVersion();
}
function compareVersion(){
    const v=current?.versions?.[$('version').value];
    if(!v) return;
    const model=current.model;
    const old=new Map(v.model.nodes.map(n=>[n.id,n]));
    const differences=[];
    for(const n of model.nodes){
        const b=old.get(n.id);
        if(!b) differences.push('新增 '+n.id);
        else if(JSON.stringify(n)!==JSON.stringify(b)) differences.push(n.id+' · '+(n.text!==b.text?(b.text||'空')+' → '+(n.text||'空'):'位置或样式变化'));
        old.delete(n.id);
    }
    for(const id of old.keys()) differences.push('删除 '+id);
    if(JSON.stringify(v.model.edges)!==JSON.stringify(model.edges)) differences.push('连线变化 '+v.model.edges.length+' → '+model.edges.length);
    $('diff').textContent=differences.join('；')||'与当前相同';
}
$('version').closest('details').ontoggle=e=>{if(e.target.open) versions().catch(showError);};
$('version').onchange=compareVersion;
$('restore').onclick=()=>{
    const version=current?.versions?.[$('version').value];
    if(!version||current.busy) return;
    remember(current);
    current.model=structuredClone(version.model);
    current.multi=[];
    changed();
};
function choices(id,items,value){
    const el=$(id);
    el.replaceChildren();
    for(const [key,title] of items) el.add(new Option(title,key));
    if(items.some(([key])=>String(key)===String(value))) el.value=value;
}
function tools(ready){
    tick();
    $('cancel').disabled=!running&&!current?.busy;
    $('disk').disabled=jobs.some(j=>j.busy);
    $('redo').disabled=!ready||!current.redo.length;
    for(const el of document.querySelectorAll('#actions button, #actions select, details button, details select, details input, #output')) el.disabled=!ready;
    if(!current?.model) return;
    const {nodes,edges}=current.model;
    if(document.activeElement!==$('output')) $('output').value=current.output||'';
    const opts=nodes.map(n=>[n.id,n.id+' '+(n.text||'').slice(0,12)]);
    const e=edges[current.edge];
    choices('wire',[['','新连接线'],...edges.map((v,i)=>[i,v.from+' → '+v.to])],current.edge);
    choices('from',opts,e?.from||current.selected);
    choices('to',opts,e?.to||nodes.find(n=>n.id!==current.selected)?.id);
    $('jump').checked=!!e?.jump;
    for(const id of ['relink','reverse','bend','straight','dropEdge','jump']) $(id).disabled=!e||!ready;
}
const uid=()=> 'n'+crypto.randomUUID().replaceAll('-','').slice(0,12);
function selection(){
    const ids=new Set([current.selected,...(current.multi||[])]);
    const groups=new Set(current.model.nodes.filter(n=>ids.has(n.id)&&n.groupId).map(n=>n.groupId));
    return current.model.nodes.filter(n=>ids.has(n.id)||groups.has(n.groupId));
}
function update(fn){
    if(!current?.model || current.busy) return;
    remember(current);
    fn(current.model);
    changed();
}
$('create').onclick=()=>update(m=>{
    let type=$('kind').value;
    const presets={pid:['rectangle','PID'],integrator:['rectangle','1/s'],sum:['ellipse','Σ'],container:['rectangle',''],text:['text','文字']};
    const [shape,text]=presets[type]||[type,''];
    const {width:w,height:h}=m.canvas;
    const size=Math.min(w,h)*.14;
    const n={type:shape,id:uid(),text,bounds:[w*.35,h*.4,type==='sum'?size:w*.24,size],fontSize:clamp(size/4,1,512)};
    if(type==='container'){
        Object.assign(n,{fill:'none',container:true,dash:2,bounds:[w*.15,h*.15,w*.7,h*.7]});
        m.nodes.unshift(n);
    } else m.nodes.push(n);
    current.selected=n.id;
    current.multi=[];
    current.edge='';
});
$('delete').onclick=()=>{
    const ids=new Set(selection().map(n=>n.id));
    if(ids.size===current.model.nodes.length) return showError(Error('至少保留一个节点'));
    update(m=>{
        m.nodes=m.nodes.filter(n=>!ids.has(n.id));
        m.edges=m.edges.filter(e=>!ids.has(e.from)&&!ids.has(e.to));
        current.multi=[]; current.edge='';
    });
};
function copy(){
    const nodes=selection(), ids=new Set(nodes.map(n=>n.id));
    clipboard=structuredClone({nodes,edges:current.model.edges.filter(e=>ids.has(e.from)&&ids.has(e.to)),job:current.id});
}
function paste(){
    if(!clipboard?.nodes?.length) return;
    update(m=>{
        const {nodes,edges}=structuredClone(clipboard);
        const ids=new Map(nodes.map(n=>[n.id,uid()]));
        const groups=new Map();
        const offset=clipboard.job===current.id?Math.max(0,Math.min(16,...nodes.flatMap(({bounds:[x,y,w,h]})=>[m.canvas.width-x-w,m.canvas.height-y-h]),
            ...edges.flatMap(e=>(e.via||[]).flatMap(([x,y])=>[m.canvas.width-x,m.canvas.height-y])))):0;
        for(const n of nodes){
            n.id=ids.get(n.id);
            n.bounds[2]=clamp(n.bounds[2],1,m.canvas.width);
            n.bounds[3]=clamp(n.bounds[3],1,m.canvas.height);
            n.bounds[0]=clamp(n.bounds[0]+offset,0,m.canvas.width-n.bounds[2]);
            n.bounds[1]=clamp(n.bounds[1]+offset,0,m.canvas.height-n.bounds[3]);
            if(n.groupId){
                if(!groups.has(n.groupId)) groups.set(n.groupId,uid());
                n.groupId=groups.get(n.groupId);
            }
            m.nodes.push(n);
        }
        for(const e of edges){
            e.from=ids.get(e.from); e.to=ids.get(e.to);
            if(e.via) e.via=e.via.map(([x,y])=>[clamp(x+offset,0,m.canvas.width),clamp(y+offset,0,m.canvas.height)]);
            m.edges.push(e);
        }
        current.selected=nodes[0].id; current.multi=nodes.map(n=>n.id);
    });
}
$('duplicate').onclick=()=>{copy();paste();};
$('group').onclick=()=>update(()=>{const id=uid();for(const n of selection()) n.groupId=id;});
$('ungroup').onclick=()=>update(()=>{for(const n of selection()) delete n.groupId;});
$('align').onchange=()=>{
    const op=$('align').value;
    $('align').value='';
    if(!op) return;
    update(m=>{
        const list=selection().map(n=>n.bounds);
        const axis=Number(['top','bottom','middle','vertical'].includes(op));
        const max=axis?m.canvas.height:m.canvas.width;
        const size=axis+2;
        if(['horizontal','vertical'].includes(op)){
            if(list.length<3) return;
            list.sort((a,b)=>a[axis]-b[axis]);
            let start=list[0][axis];
            const end=list.at(-1);
            const gap=(end[axis]+end[size]-start-list.reduce((a,b)=>a+b[size],0))/(list.length-1);
            for(const b of list){ b[axis]=clamp(start,0,max-b[size]); start+=b[size]+gap; }
        }else{
            const a=selected().bounds;
            const factor=['center','middle'].includes(op)?.5:(['right','bottom'].includes(op)?1:0);
            for(const b of list) b[axis]=clamp(a[axis]+factor*(a[size]-b[size]),0,max-b[size]);
        }
    });
};
function drag(root,target,event,preview,finish){
    if(current.busy || event.button!==0) return;
    event.stopPropagation();
    const matrix=root.getScreenCTM().inverse();
    const pos=e=>new DOMPoint(e.clientX,e.clientY).matrixTransform(matrix);
    const start=pos(event);
    target.setPointerCapture(event.pointerId);
    let moved=false;
    target.onpointermove=e=>{
        const p=pos(e);
        if(Math.hypot(p.x-start.x,p.y-start.y)<.1&&!moved) return;
        moved=true;
        preview(p.x-start.x,p.y-start.y);
    };
    target.onpointerup=()=>{
        target.onpointermove=null;
        if(moved) update(finish);
        else refresh();
    };
    target.onpointercancel=refresh;
}
function handle(root,x,y){
    return svg(root,'circle',{cx:x,cy:y,r:Math.max(3,current.model.canvas.width/145),fill:'#fcfcff',stroke:'#11695b','stroke-width':2,cursor:'move'});
}
function nodeControls(root,g,n){
    const [x,y,w,h]=n.bounds;
    const {width,height}=current.model.canvas;
    if(selection().includes(n)){
        svg(g,'rect',{width:w,height:h,stroke:'#008c72',fill:'#18c49816','stroke-width':2,'vector-effect':'non-scaling-stroke'});
        const knob=handle(root,x+w,y+h);
        knob.setAttribute('aria-label','缩放 '+n.id);
        knob.onpointerdown=e=>{
            let nw=w,nh=h;
            drag(root,knob,e,(dx,dy)=>{
                nw=clamp(w+dx,1,width-x); nh=clamp(h+dy,1,height-y);
                knob.setAttribute('cx',x+nw); knob.setAttribute('cy',y+nh);
                g.setAttribute('transform','translate('+x+' '+y+') scale('+nw/w+' '+nh/h+')');
            },()=>{
                n.bounds=[x,y,nw,nh];
                if(n.roundPx) n.roundPx=Math.min(n.roundPx,nw/2,nh/2);
            });
        };
    }
    g.onpointerdown=e=>{
        if(current.busy) return;
        if(e.shiftKey || e.ctrlKey){
            const set=new Set(current.multi||[]);
            if(n.id!==current.selected) set.has(n.id)?set.delete(n.id):set.add(n.id);
            current.multi=[...set];
            refresh(); return;
        }
        const old=selection();
        current.multi=old.includes(n)?old.map(v=>v.id):[];
        current.selected=n.id;
        current.edge='';
        const list=selection();
        const ids=new Set(list.map(v=>v.id));
        const bends=current.model.edges.filter(v=>ids.has(v.from)&&ids.has(v.to)).flatMap(v=>v.via||[]);
        const bounds=[...list.map(v=>v.bounds),...bends.map(([a,b])=>[a,b,0,0])];
        const others=current.model.nodes.filter(v=>!ids.has(v.id));
        function shift(i,value){
            let delta=value;
            if($('snap').checked && !e.altKey && value){
                let best=5;
                for(const other of others){
                    const b=other.bounds;
                    for(const factor of [0,.5,1]){
                        const d=b[i]-n.bounds[i]+factor*(b[i+2]-n.bounds[i+2]);
                        if(Math.abs(value-d)<best){best=Math.abs(value-d);delta=d;}
                    }
                }
            }
            return clamp(delta,-Math.min(...bounds.map(b=>b[i])),Math.min(...bounds.map(b=>(i?height:width)-b[i]-b[i+2])));
        }
        let dx=0,dy=0;
        drag(root,g,e,(a,b)=>{
            dx=shift(0,a);dy=shift(1,b);
            for(const item of list) root.querySelector('[data-id="'+item.id+'"]').setAttribute('transform','translate('+(item.bounds[0]+dx)+' '+(item.bounds[1]+dy)+')');
        },()=>{
            for(const b of [...list.map(v=>v.bounds),...bends]){b[0]+=dx;b[1]+=dy;}
        });
    };
}
function edgeControls(root,line,edge,index,points){
    line.setAttribute('pointer-events','stroke');
    line.onclick=()=>{current.edge=index;refresh();};
    if(index!==current.edge) return;
    line.setAttribute('stroke','#ec7820');
    (edge.via||[]).forEach(([x,y],i)=>{
        const knob=handle(root,x,y);
        knob.onpointerdown=e=>{
            let center=[x,y];
            drag(root,knob,e,(dx,dy)=>{
                center=[clamp(x+dx,0,current.model.canvas.width),clamp(y+dy,0,current.model.canvas.height)];
                points[i+1]=center;
                line.setAttribute('points',points.join(' '));
                knob.setAttribute('cx',center[0]); knob.setAttribute('cy',center[1]);
            },()=>{edge.via[i]=center;delete edge.routing;});
        };
        knob.ondblclick=()=>update(()=>edge.via.splice(i,1));
    });
}
$('wire').onchange=()=>{current.edge=$('wire').value===''?'':+$('wire').value;mode='draft';refresh();};
function endpoints(){
    return {from:$('from').value,to:$('to').value,fromAnchor:[1,.5],toAnchor:[0,.5]};
}
$('connect').onclick=()=>update(m=>{
    const e=endpoints();
    if(e.from===e.to) {delete e.fromAnchor;delete e.toAnchor;}
    current.edge=m.edges.push({...e,arrow:5})-1;
});
$('relink').onclick=()=>update(m=>{
    const e=m.edges[current.edge], next=endpoints();
    if(next.from===next.to){delete next.fromAnchor;delete next.toAnchor;delete e.fromAnchor;delete e.toAnchor;}
    Object.assign(e,next);
});
$('reverse').onclick=()=>update(m=>{
    const e=m.edges[current.edge];
    [e.arrow,e.beginArrow]=[e.beginArrow||0,e.arrow??5];
});
$('dropEdge').onclick=()=>update(m=>{m.edges.splice(current.edge,1);current.edge='';});
$('jump').onchange=()=>update(m=>m.edges[current.edge].jump=$('jump').checked);
$('straight').onclick=()=>update(m=>{delete m.edges[current.edge].via;});
$('bend').onclick=()=>update(m=>{
    const e=m.edges[current.edge];
    const center=id=>{const [x,y,w,h]=m.nodes.find(n=>n.id===id).bounds;return [x+w/2,y+h/2];};
    const first=e.via?.at(-1)||center(e.from), last=center(e.to);
    (e.via??=[]).push(first.map((a,i)=>(a+last[i])/2));
    delete e.routing;
});
function specialShape(g,n,w,h){
    if(n.type==='cylinder'){
        const r=h*.13;
        svg(g,'path',{d:'M0 '+r+'a'+w/2+' '+r+' 0 0 1 '+w+' 0v'+(h-2*r)+'a'+w/2+' '+r+' 0 0 1 -'+w+' 0Z'});
        svg(g,'ellipse',{cx:w/2,cy:r,rx:w/2,ry:r});
    }else if(n.type==='process'){
        svg(g,'rect',{width:w,height:h});
        for(const x of [w*.12,w*.88]) svg(g,'line',{x1:x,y1:0,x2:x,y2:h});
    }else{
        const pts={trapezoid:[[.2,0],[.8,0],[1,1],[0,1]],hexagon:[[.2,0],[.8,0],[1,.5],[.8,1],[.2,1],[0,.5]],io:[[.2,0],[1,0],[.8,1],[0,1]]}[n.type];
        if(!pts)return false;
        svg(g,'polygon',{points:pts.map(([x,y])=>[x*w,y*h]).join(' ')});
    }
    return true;
}
const LATEX_MAP={
    alpha:'α',beta:'β',gamma:'γ',delta:'δ',epsilon:'ε',varepsilon:'ε',zeta:'ζ',eta:'η',theta:'θ',iota:'ι',kappa:'κ',
    lambda:'λ',mu:'μ',nu:'ν',xi:'ξ',pi:'π',rho:'ρ',sigma:'σ',tau:'τ',upsilon:'υ',phi:'φ',varphi:'φ',chi:'χ',psi:'ψ',omega:'ω',
    Gamma:'Γ',Delta:'Δ',Theta:'Θ',Lambda:'Λ',Xi:'Ξ',Pi:'Π',Sigma:'Σ',Phi:'Φ',Psi:'Ψ',Omega:'Ω',
    pm:'±',mp:'∓',times:'×',cdot:'·',div:'÷',le:'≤',leq:'≤',ge:'≥',geq:'≥',ne:'≠',neq:'≠',approx:'≈',equiv:'≡',
    infty:'∞',partial:'∂',nabla:'∇',sum:'∑',prod:'∏',int:'∫',to:'→',rightarrow:'→',leftarrow:'←',leftrightarrow:'↔',circ:'°'
};
const SUB_CHARS=Object.fromEntries([...'0123456789+-=()aeoxhklmnpstij'].map((c,i)=>[c,[...'₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₒₓₕₖₗₘₙₚₛₜᵢⱼ'][i]]));
const SUP_CHARS=Object.fromEntries([...'0123456789+-=()ni'].map((c,i)=>[c,[...'⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ'][i]]));
function latexToUnicode(expr){
    if(!expr) return '';
    let s=expr.trim().replace(/^\$\$|\$\$$|^\$|\$$/g,'').replace(/\\(left|right|displaystyle)\b/g,'');
    s=s.replace(/\\(?:text|mathrm|mathbf|mathit)\{([^{}]*)\}/g,'$1');
    for(let k=0;k<4;k++) s=s.replace(/\\(?:frac|dfrac|tfrac)\{([^{}]+)\}\{([^{}]+)\}/g,(_,a,b)=>{
        const na=/[+\-\s]/.test(a)?'('+a+')':a, nb=/[+\-\s]/.test(b)?'('+b+')':b;
        return na+'/'+nb;
    });
    s=s.replace(/\\sqrt\{([^{}]+)\}/g,(_,a)=>a.length<=1?'√'+a:'√('+a+')');
    s=s.replace(/\\([A-Za-z]+)/g,(_,c)=>LATEX_MAP[c]??c);
    const script=(map,mark)=>(_,a)=>{const v=a.replace(/[{}]/g,'');return [...v].every(c=>map[c])?[...v].map(c=>map[c]).join(''):(v.length===1?mark+v:mark+'('+v+')');};
    s=s.replace(/_(\{[^{}]+\}|.)/g,script(SUB_CHARS,'_')).replace(/\^(\{[^{}]+\}|.)/g,script(SUP_CHARS,'^'));
    return s.replace(/[{}]/g,'').replace(/\s{2,}/g,' ').trim();
}
for(const sym of ['α','β','γ','Δ','θ','λ','μ','π','σ','ω','Σ','∫','∂','∇','±','×','≤','≥','≠','∞','1/s','→']){
    const b=element('button',sym,$('symbols'));
    b.type='button';
    b.onclick=()=>{
        const node=selected();
        if(!node||current.busy) return;
        remember(current);
        node.text=(node.text||'')+sym;
        changed();
    };
}
function renderMetrics(){
    const box=$('metrics');
    if(!box) return;
    box.replaceChildren();
    const q=current?.quality, ev=current?.evaluation;
    if(q?.score!=null){
        element('div','视觉评分 '+q.score+' · 边缘 F1 '+(q.edge_f1*100).toFixed(1)+'% · 色彩 '+q.color_score,box);
        if(q.arrow_check?.checked){
            const a=q.arrow_check;
            const line=element('div','箭头方向一致性 '+(a.arrow_consistency*100).toFixed(1)+'% ('+a.matched+'/'+a.checked+')'+(a.reversed.length?' · 反向边 #'+a.reversed.map(i=>i+1).join(', #'):''),box);
            if(a.reversed.length) line.className='bad';
        }
    }
    if(ev?.dimensions){
        element('strong','六维综合评分 '+ev.overall_score+' / 100',box);
        const labels={shape_accuracy:'图形识别 (20%)',text_accuracy:'文字识别 (20%)',connection_accuracy:'连接关系 (25%)',
            arrow_accuracy:'箭头方向 (15%)',layout_fidelity:'布局还原 (10%)',style_fidelity:'样式还原 (10%)'};
        for(const [k,title] of Object.entries(labels)){
            element('div',title+'：'+(ev.dimensions[k]*100).toFixed(1)+'%',box);
        }
    }
}
$('evalRef').onclick=()=>$('refFile').click();
$('refFile').onchange=async()=>{
    const file=$('refFile').files[0];
    $('refFile').value='';
    if(!file||!current?.model) return;
    try{
        const reference=JSON.parse(await file.text());
        current.evaluation=await post('/evaluate',JSON.stringify({model:current.model,reference}));
        renderMetrics();
    }catch(e){showError(e);}
};
document.addEventListener('keydown',e=>{
    if(!current?.model||current.busy||e.target.matches('input,textarea,select'))return;
    const key=e.key.toLowerCase();
    if(e.ctrlKey||e.metaKey){
        const action={z:()=>travel(e.shiftKey),y:()=>travel(true),c:copy,v:paste,s:()=>persist(current),d:()=>$('duplicate').click()}[key];
        if(action){e.preventDefault();action();}
    }else if(key==='delete') $('delete').click();
});
refresh();
recover().catch(showError);
