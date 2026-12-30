function escapeHTML(s) { return String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }
function safeLink(href) { return /^(https?:\/\/[^\s]+|#[^\s]*)$/i.test(href) && !/[\u0000-\u0020\u007f]/.test(href); }
marked.use({gfm:true, breaks:false, renderer:{
 html(token) { return escapeHTML(token.text); },
 image(token) { return '<span class="image-note">[Image: '+escapeHTML(token.text || 'omitted')+']</span>'; },
 link(token) { const label=this.parser.parseInline(token.tokens); return safeLink(token.href) ? '<a href="'+escapeHTML(token.href)+'" rel="noreferrer">'+label+'</a>' : label; }
}});
function renderMarkdown(source) { return marked.parse(source); }
