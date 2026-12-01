const fs=require('node:fs'),path=require('node:path');
process.chdir(__dirname);
const read=p=>fs.readFileSync(p,'utf8'), base='../day-rows/baseline.html';
let html=read(base).replace(/<link rel="stylesheet" href="([^"]+)">/g,(_,file)=>{
 const p=path.resolve('../day-rows',file);
 return '<style>'+read(p).replace(/url\((['"]?)([^)'"\s]+)\1\)/g,(all,q,url)=>{
  if(url.startsWith('data:')||url.startsWith('#'))return all;
  const asset=path.resolve(path.dirname(p),url.split('?')[0]);
  return fs.existsSync(asset)?'url(data:application/octet-stream;base64,'+fs.readFileSync(asset).toString('base64')+')':'none';
 })+'</style>';
});
const css='<style>.fit-label{display:inline-flex;align-items:center;gap:.35rem;margin:0;white-space:nowrap;font-size:.82rem;cursor:pointer;color:var(--app-text)}.fit-label input{margin:0;accent-color:var(--app-accent)}.app-week-toolbar-primary{display:flex;align-items:center;gap:.65rem;flex-wrap:wrap}#view{overflow:auto;overscroll-behavior:contain;touch-action:none;user-select:none;cursor:grab}#view:active{cursor:grabbing}#view:focus-visible{outline:2px solid var(--app-accent);outline-offset:-2px}#surface{position:relative;overflow:clip}#surface>.roster-grid-frame{position:absolute;left:0;top:0;transform-origin:top left}</style>';
html=html.replace('</head>',css+'</head>').replace('disabled>Published</span>','disabled>Published</span><label class="fit-label"><input id="fit-week" type="checkbox" aria-controls="view"> Fit whole week</label>').replace('<div class="baseline">','<div class="baseline"><div id="view" tabindex="0" role="region" aria-label="Week overview" aria-keyshortcuts="+ - ArrowLeft ArrowRight ArrowUp ArrowDown Home Escape" hidden><div id="surface"></div></div>').replace(/<footer[^>]*>[^<]*<\/footer>/,'').replace('</body>','<script>'+read('camera.js')+'</script></body>').replace('<title>Baseline day rows · Bepis roster review','<title>Roster · Bepis');
fs.writeFileSync('index.html',html);
