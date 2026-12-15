// Offline fixture. Use Node 22+ with marked and katex on NODE_PATH.
const fs = require('node:fs');
const path = require('node:path');
const { marked } = require('marked');
const katex = require('katex');
const output = process.argv[2] || '.build/interaction/article.html';
const math = [];
const source = fs.readFileSync(path.join(__dirname, 'LongCaptureArticle.md'), 'utf8')
    .replace(/\$\$([\s\S]*?)\$\$|\$([^\n$]+?)\$/g, (_, block, inline) => {
        const i = math.push(katex.renderToString((block ?? inline).trim(), {
            displayMode: block !== undefined, output: 'html', throwOnError: true, trust: false
        }));
        return 'TAIOFORMULA' + i + 'END';
    });
const article = marked.parse(source).replace(/TAIOFORMULA(\d+)END/g, (_, n) => math[n - 1]);
const folder = path.dirname(require.resolve('katex'));
const css = fs.readFileSync(path.join(folder, 'katex.min.css'), 'utf8');
fs.mkdirSync(path.dirname(output), {recursive:true});
const root = require('node:url').pathToFileURL(folder + '/').href;
const content = htmlTag();
function htmlTag() {
return '<!doctype html><html lang="zh-CN"><meta charset="utf-8"><title>TAIO Math</title><style>' +
css.replaceAll('url(fonts/', 'url(' + root + 'fonts/') +
'body{margin:0;background:#ebebec;color:#212226;font:17px/1.72 -apple-system,sans-serif}'+
'main{width:766px;background:white;margin:0 auto}section{height:418px;overflow:auto;scrollbar-width:none;overscroll-behavior:contain}'+
'body,section,article{overflow-anchor:none}article{padding:8px 26px 24px;display:flow-root}h1{font-size:29px}h2{font-size:22px;margin:1.38em 0 .52em}h3{font-size:18px}'+
'p{margin:16px 0}table{border-collapse:collapse;width:100%;font-size:16px}td,th{border-bottom:1px solid #ddd;padding:9px 10px}th{background:#f5f6f8}'+
'.katex-display{margin:30px 0}blockquote{border-left:3px solid #30648a;padding:2px 15px;margin:18px 0;color:#314d60;background:#eff6fa;font-size:15px}'+
'header,footer{box-sizing:border-box;padding:0 24px;font-size:13px;color:#485663;display:flex;align-items:center;justify-content:space-between;background:#f8f9fa}header{border-bottom:1px solid #ddd;height:38px}footer{height:32px;border-top:1px solid #ddd}'+
'body.full section{height:auto;overflow:visible}body.live main{position:fixed;left:calc(50% - 383px);top:calc(50% - 244px)}'+
'body:not(.live) main{margin:0}hr{border:0;border-top:1px solid #ddd}'+
'</style><body><main><header><b>读书笔记　/　矩阵计算</b><span>本地阅读</span></header><section><article>'+article+
'</article></section><footer><span>注意力缓存与张量形状</span><span>数学笔记 · 07</span></footer></main>'+
'<script>'+browser.toString()+';browser()</script></body></html>';
}

function browser() {
    const mode = location.search.slice(1) || 'native';
    const box = document.querySelector('section');
    document.body.className = mode === 'full' ? 'full' : 'live';
    function report() {
        document.title = ['TAIO-MATH', innerWidth, innerHeight, box.scrollHeight, box.scrollTop, mode].join('_');
    }
    document.fonts.ready.then(() => { report(); box.addEventListener('scroll', report); });
    if (mode === 'variable') {
        let n = 0;
        box.addEventListener('wheel', e => {
            e.preventDefault();
            const multiplier = [0.5, 1.4, 2.5, 1, 0.65, 1.8, 0.75][n++ % 7];
            const delta = Math.round(e.deltaY * multiplier);
            const immediate = Math.round(delta * 0.58);
            box.scrollBy(0, immediate);
            setTimeout(() => box.scrollBy(0, delta - immediate), 115);
        }, {passive: false});
    }
}
fs.writeFileSync(output, content);
console.log(output, math.length, 'equations', (article.match(/<table>/g) || []).length, 'tables');
