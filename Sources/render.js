function escapeHTML(s) { return String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }
// Escapes markup but keeps entities the writer typed, such as &copy;.
function escapeText(s) { return String(s).replace(/&(?!(?:#\d{1,7}|#[Xx][a-fA-F0-9]{1,6}|\w+);)|[<>"']/g, escapeHTML); }
function safeLink(href) { return /^(https?:\/\/[^\s]+|#[^\s]*)$/i.test(href) && !/[\u0000-\u0020\u007f]/.test(href); }
marked.use({gfm:true, breaks:false, renderer:{
 html(token) { return escapeHTML(token.text); },
 // marked passes text through unescaped after a raw <code>, <pre>, <kbd> or <script> tag. Always escape it.
 text(token) { return token.tokens ? this.parser.parseInline(token.tokens) : escapeText(token.text); },
 image(token) { return '<span class="image-note">[Image: '+escapeHTML(token.text || 'omitted')+']</span>'; },
 link(token) { const label=this.parser.parseInline(token.tokens); return safeLink(token.href) ? '<a href="'+escapeHTML(token.href)+'" rel="noreferrer">'+label+'</a>' : label; }
}});
function renderMarkdown(source) { return marked.parse(source); }
