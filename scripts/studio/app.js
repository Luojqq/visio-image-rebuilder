'use strict';
const $ = id => document.getElementById(id);
const jobs = [];
let current, mode = 'draft', zoom = 1, pending = Promise.resolve();
const clamp = (x, min, max) => Math.max(min, Math.min(max, x));
function element(tag, text, parent) {
    const el = document.createElement(tag);
    el.textContent = text;
    parent.append(el);
    return el;
}
async function post(path, body, key="") {
    const response = await fetch(path, {method:'POST', headers:{'X-Studio':'1','X-Task':key}, body});
    const data = await response.json();
    if (!response.ok) throw new Error(data.error);
    return data;
}
function enqueue(job, status, task) {
    job.key = crypto.randomUUID();
    job.busy = true;
    job.canceled = false;
    job.error = '';
    job.status = '排队中';
    pending = pending.then(async () => {
        while (paused && !job.canceled) await new Promise(resolve => setTimeout(resolve,150));
        if (job.canceled) { job.busy=false; job.status='已取消'; refresh(); return; }
        running = job;
        job.started = Date.now();
        job.status = status;
        refresh();
        try {
            await task();
        } catch (error) {
            job.status = job.canceled ? '已取消' : '失败';
            job.error = error.message;
        } finally {
            running=null; job.busy = false;
            refresh();
        }
    });
    refresh();
}
function parseJob(job) {
    const lang = $('lang').value;
    enqueue(job, '识别中…', async () => {
        const data = await post(job.json ? '/import' : '/parse/' + lang, job.file, job.key);
        if (job.canceled) throw Error('已取消');
        Object.assign(job, data, {status:'可编辑', selected:data.model.nodes[0].id});
        persist(job);
    });
}
function add(files) {
    const start = jobs.length;
    for (const file of files) {
        const json = /[.]json$/i.test(file.name);
        const job = {file, json, url:json ? null : URL.createObjectURL(file), history:[], redo:[]};
        jobs.push(job);
        parseJob(job);
    }
    if (jobs[start]) select(jobs[start]);
}
function select(job) {
    current = job;
    mode = 'draft';
    zoom = 1;
    refresh();
    if ($('version').closest('details').open) versions().catch(showError);
}
function run(job, correct=false) {
    if (!job?.model || job.busy) return;
    const formats = [...document.querySelectorAll('.checks input:checked')].map(el => el.value);
    job.lastCorrect = correct;
    job.files = job.score = job.quality = job.folder = null;
    enqueue(job, correct ? '纠错中…' : '导出中…', async () => {
        const result = await post('/export', JSON.stringify({id:job.id, model:job.model, correct, formats, output:job.output}),job.key);
        if (job.canceled) throw Error('已取消');
        if (correct) remember(job);
        Object.assign(job, result, {status:correct ? '已纠错' : '已导出'});
        if (correct) persist(job);
        if (job === current) mode = 'compare';
    });
}
function remember(job) {
    job.redo = [];
    if (job.history.length >= 40) job.history.shift();
    job.history.push(structuredClone(job.model));
}
function changed() {
    persist(current);
    Object.assign(current, {files:null, score:null, quality:null, folder:null, error:'', status:'已修改'});
    mode = 'draft';
    refresh();
}
function selected() {
    return current?.model?.nodes.find(n => n.id === current.selected);
}
function inspector() {
    const node = selected();
    $('inspector').hidden = !node;
    $('hint').hidden = !!node;
    if (!node) return;
    $('node').replaceChildren();
    for (const n of current.model.nodes) {
        const option = element('option', n.id + ' · ' + (n.text || n.type), $('node'));
        option.value = n.id;
    }
    $('node').value = node.id;
    $('text').value = node.text || '';
    $('latex').value = node.latex || '';
    ['x','y','w','h'].forEach((key,i) => $(key).value = +node.bounds[i].toFixed(2));
    $('fontSize').value = node.fontSize || 12;
    $('fill').value = node.fill && node.fill !== 'none' ? node.fill : '#ffffff';
    $('transparent').checked = node.fill === 'none' || node.type === 'text';
    for (const input of $('inspector').querySelectorAll('input,textarea')) {
        input.disabled = current.busy || (node.type === 'text' && ['fill','transparent'].includes(input.id));
    }
}
function edit(event) {
    const key = event.target.id, node = selected();
    if (!node || current.busy || key === 'node') return;
    const value = event.target.value;
    if ((key === 'text' && node.type === 'text' && !value.trim()) || (key !== 'text' && key !== 'latex' && !value)) {
        inspector();
        return;
    }
    remember(current);
    if (key === 'text') node.text = value;
    else if (key === 'latex') {
        const expr = value.trim();
        if (expr) {
            node.latex = expr;
            node.text = latexToUnicode(expr);
        } else {
            delete node.latex;
        }
    }
    else if (key === 'transparent') node.fill = $('transparent').checked ? 'none' : $('fill').value;
    else if (key === 'fill') node.fill = value;
    else if (key === 'fontSize') node.fontSize = clamp(+value,1,512);
    else {
        const {width,height} = current.model.canvas;
        const b = node.bounds;
        const i = ['x','y','w','h'].indexOf(key);
        b[i] = clamp(+value, i < 2 ? 0 : 1, (i%2 ? height : width) - b[(i+2)%4]);
        if (node.roundPx) node.roundPx = Math.min(node.roundPx,b[2]/2,b[3]/2);
    }
    changed();
}
function svg(parent, tag, attrs={}) {
    const el = document.createElementNS('http://www.w3.org/2000/svg',tag);
    for (const [key,value] of Object.entries(attrs)) el.setAttribute(key,value);
    parent.append(el);
    return el;
}
function draw(parent) {
    const {nodes, edges, paths, canvas} = current.model;
    const root = svg(parent,'svg',{viewBox:[0,0,canvas.width,canvas.height].join(' ')});
    const marker = svg(svg(root,'defs'),'marker',{id:'tip',markerWidth:7,markerHeight:7,refX:6,refY:3,orient:'auto-start-reverse'});
    svg(marker,'path',{d:'M0 0L6 3L0 6Z',fill:'#334644'});
    const map = new Map(nodes.map(n => [n.id,n]));
    function anchor(id, at=[.5,.5]) {
        const [x,y,w,h] = map.get(id).bounds;
        return [x+w*at[0],y+h*at[1]];
    }
    function line(points, spec) {
        svg(root,'polyline',{points:points.join(' '),fill:'none',stroke:spec.stroke || '#334644',
            'stroke-width':(spec.linePt || 1)*1.33,'stroke-dasharray':spec.dash>1?'6 4':'none',
            'marker-start':spec.beginArrow?'url(#tip)':'none','marker-end':spec.arrow?'url(#tip)':'none'});
    }
    for (const path of paths || []) line(path.points,path);
    edges.forEach((e,i) => {
        const points = [anchor(e.from,e.fromAnchor),...(e.via || []),anchor(e.to,e.toAnchor)];
        line(points,{arrow:5,...e});
        edgeControls(root,root.lastChild,e,i,points);
    });
    for (const n of nodes) {
        const [x,y,w,h] = n.bounds;
        const group = svg(root,'g',{'data-id':n.id,transform:'translate('+x+' '+y+')',
            'pointer-events':'all',fill:n.type==='text'?'none':n.fill || '#C6D8F0',
            stroke:n.type==='text'?'none':n.stroke || '#00B0F0','stroke-width':(n.linePt || 1)*1.33,
            'stroke-dasharray':n.dash>1?'6 4':'none'});
        if (specialShape(group,n,w,h)) {}
        else if (n.type === 'ellipse') svg(group,'ellipse',{cx:w/2,cy:h/2,rx:w/2,ry:h/2});
        else if (n.type === 'diamond') svg(group,'polygon',{points:[[0,h/2],[w/2,0],[w,h/2],[w/2,h]].join(' ')});
        else svg(group,'rect',{width:w,height:h,rx:n.roundPx || 0});
        const label = n.text || (n.latex ? latexToUnicode(n.latex) : '');
        if (label) {
            const lines = label.split('\n'), size = (n.fontSize || 12)*(canvas.dpi || 96)/72;
            lines.forEach((text,i) => {
                svg(group,'text',{x:w/2,y:h/2+(i-(lines.length-1)/2)*size,
                    'text-anchor':'middle','dominant-baseline':'central','font-size':size,
                    'font-family':n.font || 'SimSun','font-weight':n.bold?700:400,
                    fill:n.textColor || '#111111',stroke:'none'}).textContent = text;
            });
        }
        nodeControls(root,group,n);
    }
}
function display() {
    const panes = $('panes');
    panes.replaceChildren();
    panes.hidden = !current;
    $('empty').hidden = !!current;
    if (!current) return;
    panes.style.width = zoom*100+'%';
    $('zoom').textContent = zoom===1?'适应':Math.round(zoom*100)+'%';
    function pane(title,url) {
        const figure = element('figure','',panes);
        element('figcaption',title,figure);
        if (url) {
            const image = element('img','',figure);
            image.src = url;
            image.alt = title;
        } else draw(figure);
    }
    if (current.url && (!current.model || mode==='compare')) pane('原图',current.url);
    if (!current.model) return;
    if (mode!=='draft' && current.files) pane('Visio 实际渲染',current.files['diagram.png']);
    else pane('编辑草图 · 走线与字体以 Visio 导出为准');
}
function refresh() {
    $('queue').replaceChildren();
    $('count').textContent = jobs.length;
    for (const job of jobs) {
        const row = element('div','',$('queue'));
        row.className = 'item' + (job===current?' active':'');
        const button = element('button',job.file.name,row);
        button.title = job.file.name;
        button.onclick = () => select(job);
        element('small',job.status,button).className = job.error?'bad':'';
        if (!job.busy) {
            if (!job.model) element('button','重试',row).onclick = () => parseJob(job);
            else if (job.status === '失败' || job.status === '已取消') element('button','重试',row).onclick = () => run(job, !!job.lastCorrect);
            const remove = element('button','×',row);
            remove.title = '移出队列';
            remove.onclick = () => {
                jobs.splice(jobs.indexOf(job),1);
                if(job.url) URL.revokeObjectURL(job.url);
                if(job.id) post('/remove',JSON.stringify({id:job.id})).catch(showError);
                if (current===job) select(jobs[0]); else refresh();
            };
        }
    }
    const ready = current?.model && !current.busy;
    if (current?.model && !selected()) current.selected = current.model.nodes[0].id;
    $('export').disabled = !ready;
    $('correct').disabled = !ready || current.json;
    tools(ready);
    $('bundle').hidden = !jobs.some(j=>j.files) || jobs.some(j=>j.busy);
    $('exportAll').disabled = !jobs.some(j=>j.model) || jobs.some(j=>j.busy);
    $('undo').disabled = !ready || !current.history.length;
    $('status').textContent = current ? current.error || current.status + (current.model?
        ' · '+current.model.nodes.length+' 个节点 · '+current.model.edges.length+' 条连接':'') : '等待添加图片';
    const arrows = current?.quality?.arrow_check;
    const arrowText = arrows?.checked ? (arrows.reversed?.length ? ' · ⚠ 疑似反向箭头 ' + arrows.reversed.length : ' · 箭头 ' + arrows.matched + '/' + arrows.checked) : '';
    $('score').textContent = current?.score!=null?'视觉评分 '+current.score+' / 100'+arrowText:'';
    renderMetrics();
    for (const tab of document.querySelectorAll('[data-mode]')) {
        tab.classList.toggle('active',tab.dataset.mode===mode);
        tab.disabled = !current?.model || (tab.dataset.mode==='render' && !current.files);
    }
    $('downloads').replaceChildren();
    if (current?.model) {
        const json = element('a','当前 JSON',$('downloads'));
        json.href = 'data:application/json;charset=utf-8,'+encodeURIComponent(JSON.stringify(current.model,null,2));
        json.download = current.file.name+'.json';
    }
    if (current?.files) {
        for (const [name,url] of Object.entries(current.files)) {
            if (name==='diagram.json') continue;
            const link = element('a',name.replace('diagram.','').toUpperCase(),$('downloads'));
            link.href = url;
            link.download = current.output && name.startsWith('diagram.') ? current.output+name.slice(7) : current.file.name+'-'+name;
        }
        element('div',current.folder,$('downloads'));
    }
    if (!$('inspector').contains(document.activeElement) || document.activeElement === $('node')) inspector();
    display();
}
$('choose').onclick = $('add').onclick = () => $('files').click();
$('files').onchange = () => { add($('files').files); $('files').value=''; };
$('example').onclick = async () => {
    const file = await (await fetch('/example')).blob();
    add([new File([file],'pid-source.png',{type:'image/png'})]);
};
document.ondragover = e => { e.preventDefault(); document.body.classList.add('drag'); };
document.ondragleave = e => { if (!e.relatedTarget) document.body.classList.remove('drag'); };
document.ondrop = e => { e.preventDefault(); document.body.classList.remove('drag'); add(e.dataTransfer.files); };
$('export').onclick = () => run(current);
$('exportAll').onclick = () => jobs.forEach(job => run(job));
$('bundle').onclick = async () => {
    $('bundle').disabled = true;
    try {
        const items = jobs.filter(j=>j.files).map(j=>({
            id:j.id, name:j.output || j.file.name, custom:!!j.output, revision:j.revision, corrected:j.corrected
        }));
        const result = await post('/bundle', JSON.stringify(items));
        const link = document.createElement('a');
        link.href = result.url;
        link.download = 'diagrams.zip';
        link.click();
    } catch (error) {
        $('status').textContent = error.message;
    } finally {
        $('bundle').disabled = false;
    }
};
$('correct').onclick = () => run(current,true);
$('undo').onclick = () => travel(false);
$('node').onchange = e => { current.selected=e.target.value; current.multi=[]; current.edge=''; refresh(); };
$('inspector').onchange = edit;
for (const tab of document.querySelectorAll('[data-mode]')) {
    tab.onclick = () => { mode=tab.dataset.mode; refresh(); };
}
$('minus').onclick = () => { zoom=Math.max(.5,zoom-.25); display(); };
$('plus').onclick = () => { zoom=Math.min(5,zoom+.25); display(); };
$('zoom').onclick = () => { zoom=1; display(); };
