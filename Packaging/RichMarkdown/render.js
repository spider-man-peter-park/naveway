"use strict";

let generation = 0;
async function renderDocument(source, remoteImages) {
    const current = ++generation;
    const md = window.markdownit({html:false, linkify:false, breaks:true, highlight(code, lang) {
        if (lang && hljs.getLanguage(lang)) return hljs.highlight(code,{language:lang,ignoreIllegals:true}).value;
        return "";
    }});
    const safeImage = value => /^data:image\/(?:png|gif|jpeg|webp);base64,/i.test(value) || (remoteImages && /^https:\/\//i.test(value));
    const pluginLink = value => /^bob-plugin:\/\//i.test(value);
    function pluginImage(value) {
        const match = /^bob-plugin:\/\/[a-z0-9.]+\/([^?#]+)$/.exec(value);
        if (!match) return false;
        try {
            return decodeURIComponent(match[1]).split("/").every(part => part && part !== "." && part !== "..");
        } catch { return false; }
    }
    md.validateLink = value => /^https?:\/\//i.test(value) || value.startsWith("#") || safeImage(value) || pluginLink(value);
    md.renderer.rules.link_open = (tokens, index, options, env, renderer) => {
        const token = tokens[index];
        if (pluginLink(token.attrGet("href") || "")) token.attrs.splice(token.attrIndex("href"), 1);
        return renderer.renderToken(tokens, index, options);
    };
    const originalImage = md.renderer.rules.image;
    md.renderer.rules.image = (tokens, index, ...args) => {
        const token = tokens[index], path = token.attrGet("src") || "";
        if (safeImage(path) || pluginImage(path)) return originalImage(tokens, index, ...args);
        return md.utils.escapeHtml(token.content || "Image");
    };
    md.renderer.rules.table_open = () => '<div class="table-scroll" tabindex="0"><table>\n';
    md.renderer.rules.table_close = () => "</table></div>\n";
    function tex(formula, block) {
        return katex.renderToString(formula,{displayMode:block, throwOnError:false, trust:false, strict:"ignore", output:"mathml", maxExpand:500});
    }
    md.inline.ruler.before("escape", "naveway-math", function(state, silent) {
        const start=state.pos;
        if (state.src[start] !== "$" || state.src[start+1] === "$" || /\s/.test(state.src[start+1] || " ")) return false;
        let end=start+1;
        while ((end=state.src.indexOf("$",end)) >= 0 && state.src[end-1] === "\\") end++;
        // In a price range like $5–$10, the second dollar starts another amount.
        if (end <= start+1 || /\s/.test(state.src[end-1]) || /\d/.test(state.src[end+1])) return false;
        const content=state.src.slice(start+1,end);
        if (content.includes("\n")) return false;
        if (!silent) state.push("math_inline", "math", 0).content=content;
        state.pos=end+1;
        return true;
    });
    md.renderer.rules.math_inline = (tokens, i) => tex(tokens[i].content,false);
    md.block.ruler.before("fence","naveway-math-block",function(state,start,end,silent) {
        const first=state.src.slice(state.bMarks[start]+state.tShift[start],state.eMarks[start]).trim();
        if (!first.startsWith("$$")) return false;
        let lines=[first.slice(2)], next=start+1;
        while (!lines[lines.length-1].trimEnd().endsWith("$$") && next<end) {
            lines.push(state.src.slice(state.bMarks[next]+state.tShift[next],state.eMarks[next]));
            next++;
        }
        if (!lines[lines.length-1].trimEnd().endsWith("$$")) return false;
        if (silent) return true;
        const token=state.push("math_block","math",0);
        token.content=lines.join("\n").trimEnd().slice(0,-2);
        state.line=next;
        return true;
    });
    md.renderer.rules.math_block = (tokens,i) => tex(tokens[i].content,true);
    const main=document.getElementById("document");
    main.innerHTML=md.render(source);
    // Mermaid's default error SVG is appended to the body, outside the
    // translated text. Keep the original code block as the only fallback.
    mermaid.initialize({startOnLoad:false,securityLevel:"strict",maxTextSize:40000,suppressErrorRendering:true,
        secure:["securityLevel","startOnLoad","maxTextSize","suppressErrorRendering","htmlLabels","flowchart","themeCSS"],htmlLabels:false,
        flowchart:{htmlLabels:false},theme:matchMedia("(prefers-color-scheme: dark)").matches ? "dark":"default"});
    let index=0;
    for (const block of main.querySelectorAll("pre > code.language-mermaid")) {
        if (current !== generation) return;
        const text=block.textContent;
        if (text.length>40000 || index>=12) continue;
        try {
            const rendered=await mermaid.render("navewayDiagram"+current+"x"+(++index),text);
            if (current !== generation || !block.isConnected) return;
            const figure=document.createElement("figure");
            figure.innerHTML=rendered.svg;
            if (!remoteImages) figure.querySelectorAll("image,foreignObject img").forEach(node=>node.remove());
            block.parentNode.replaceWith(figure);
        } catch { /* Keep readable diagram source if its syntax is unsupported. */ }
    }
}
