import Foundation
import WebKit

/// Bare web addresses and e-mail addresses in an HTML body become links, as
/// in Gmail: "Accept here: https://…" or "Contact editor@example.com" written
/// as text, without an `<a>`.
///
/// Detection is `PlainTextLinks`, the plain-text body's own, so both bodies
/// link the same things. The app-injected `script` collects the text nodes
/// of the parsed document and asks the host for their links through
/// `handlerName` (a message handler with a reply); the host answers UTF-16
/// ranges and URLs, and the script splits the text nodes and wraps each range
/// in an `<a href>` built with DOM calls. No markup is concatenated, nothing
/// is fetched, and a click takes the same path as any link of the message:
/// `decidePolicyFor`, the `http`/`https`/`mailto` allow-list, the system.
///
/// Not linked: text already inside a link, and text in `script`, `style`,
/// `textarea`, `code`, `kbd`, `samp` (code is shown as written), form
/// controls, `title`, `noscript`, `template`, SVG and MathML. Text in `pre`
/// is linked, as in Gmail. Attributes are never read.
enum HTMLAutolink {
    static let handlerName = "mmAutolink"

    /// Bound on the text nodes sent per document; the scan budget in UTF-16
    /// units and the link count are `PlainTextLinks`' own, over the whole
    /// document.
    static let maxNodes = 2_000
    /// Bound on the text nodes the script walks, sent or not.
    static let maxVisitedNodes = 100_000

    /// Ancestors whose text is left as written.
    static let skippedAncestors =
        "a,script,style,textarea,code,kbd,samp,button,select,option,title,noscript,template,svg,math"

    /// Links for each text, in order. Texts past the scan budget, the node
    /// bound or the link bound get none; a non-string gets none.
    static func links(inTexts texts: [Any]) -> [[PlainTextLinks.Link]] {
        var budget = PlainTextLinks.maxScanLength
        var linksLeft = PlainTextLinks.maxLinks
        return texts.prefix(maxNodes).map { item in
            guard let text = item as? String, linksLeft > 0 else { return [] }
            let length = (text as NSString).length
            guard length <= budget else {
                budget = 0
                return []
            }
            budget -= length
            let found = Array(PlainTextLinks.links(in: text).prefix(linksLeft))
            linksLeft -= found.count
            return found
        }
    }

    /// The reply to the script: per text, `[start, length, href]` triples.
    static func reply(for body: Any) -> [[[Any]]] {
        guard let texts = body as? [Any] else { return [] }
        return links(inTexts: texts).map { links in
            links.map { [$0.range.location, $0.range.length, $0.url.absoluteString] }
        }
    }

    /// App-injected user script at document end, after the contrast pass:
    /// a new link takes the contrast class of the element it sits in, so it
    /// gets the same link colour as the authored links around it.
    static var script: String {
        """
        (function(){
          var h=null;
          try{ h=window.webkit.messageHandlers.\(handlerName); }catch(e){}
          if(!h||!document.body) return;
          var SKIP='\(skippedAncestors)';
          var HINT=/:\\/\\/|@|www\\./i;
          var MAX_CHARS=\(PlainTextLinks.maxScanLength), MAX_NODES=\(maxNodes), MAX_VISITED=\(maxVisitedNodes);
          var ON_LIGHT='\(HTMLBodyDarkMode.fgOnLightClass)', ON_DARK='\(HTMLBodyDarkMode.fgOnDarkClass)';
          var nodes=[], texts=[], total=0, visited=0;
          var w=document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          for(var n=w.nextNode(); n; n=w.nextNode()){
            /* Skipped text counts too: a huge body stops the walk. */
            if(++visited>MAX_VISITED) break;
            var t=n.data;
            if(t.length<5||!HINT.test(t)) continue;
            var p=n.parentElement;
            if(!p||p.closest(SKIP)) continue;
            if(total+t.length>MAX_CHARS) break;
            total+=t.length; nodes.push(n); texts.push(t);
            if(nodes.length>=MAX_NODES) break;
          }
          if(!nodes.length) return;
          var sent;
          try{ sent=h.postMessage(texts); }catch(e){ return; }
          if(!sent||typeof sent.then!=='function') return;
          sent.then(function(res){
            if(!Array.isArray(res)) return;
            for(var i=0;i<nodes.length&&i<res.length;i++){
              var node=nodes[i], links=res[i], parent=node.parentNode;
              if(!parent||!node.isConnected||node.data!==texts[i]||!Array.isArray(links)) continue;
              /* Last link first: the earlier offsets stay valid on node. */
              for(var j=links.length-1;j>=0;j--){
                var l=links[j];
                if(!Array.isArray(l)) continue;
                var s=l[0], len=l[1], href=l[2];
                if(typeof s!=='number'||typeof len!=='number'||typeof href!=='string') continue;
                if(s<0||len<=0||s+len>node.data.length) continue;
                node.splitText(s+len);
                var mid=node.splitText(s);
                var a=document.createElement('a');
                a.setAttribute('href', href);
                a.textContent=mid.data;
                if(parent.classList){
                  if(parent.classList.contains(ON_LIGHT)) a.classList.add(ON_LIGHT);
                  else if(parent.classList.contains(ON_DARK)) a.classList.add(ON_DARK);
                }
                parent.replaceChild(a, mid);
              }
            }
          }, function(){});
        })();
        """
    }
}

/// Answers `HTMLAutolink.script`. Stateless, so one per configuration serves
/// every message that view shows, pre-renders included.
final class HTMLAutolinkHandler: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame else {
            replyHandler(nil, nil)
            return
        }
        replyHandler(HTMLAutolink.reply(for: message.body), nil)
    }
}
