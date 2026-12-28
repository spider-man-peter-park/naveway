"use strict";

const service = require("./service");
const incomplete = "The provider did not complete the translation.";
const invalid = "The provider returned an invalid translation stream.";

function streaming(query) {
  return $option.responseMode === "stream" && typeof $http.streamRequest === "function" &&
    typeof query.onStream === "function";
}

function checkStatus(status) {
  if (status === 401 || status === 403) throw Error("The provider denied the request. Check the API key and model access.");
  if (status === 429) throw Error("The provider rate-limited the request. Try again later.");
  if (!(status >= 200 && status < 300)) throw Error(incomplete);
}

async function translate(query, finish, request, parse) {
  const stream = streaming(query);
  let text = "";
  let reasoning = "";
  let ended = false;
  function accept(frame) {
    if (!frame || typeof frame !== "object" || Array.isArray(frame)) throw Error(stream ? invalid : incomplete);
    if (frame.error || frame.type === "error") throw Error(incomplete);
    const part = parse(frame, stream);
    if (ended && (part.text || part.reasoning)) throw Error(invalid);
    ended ||= part.ended === true;
    const summary = (part.reasoning || "").slice(0, 65536 - reasoning.length);
    if (!part.text && !summary) return;
    text += part.text || "";
    reasoning += summary;
    if (stream) query.onStream({from: query.from, to: query.to, content: {format: "markdown", text},
      thinkInfo: reasoning ? {content: reasoning} : undefined});
  }
  const base = {...request, method: "POST", timeout: 30, cancelSignal: query.cancelSignal};
  if (stream) {
    const streamHandler = service.sseMessages(message => {
      if (!message.trim()) return;
      let frame;
      try { frame = JSON.parse(message); } catch { throw Error(invalid); }
      accept(frame);
    });
    const response = await $http.streamRequest({...base, header: {...base.header, Accept: "text/event-stream"}, streamHandler});
    checkStatus(response?.response?.statusCode);
    if (!ended) throw Error("The provider ended the translation stream before completion.");
  } else {
    const response = await $http.request(base);
    checkStatus(response?.response?.statusCode);
    accept(response?.data);
  }
  if (!text.trim() && reasoning.trim()) throw Error("The provider returned reasoning without a translation.");
  service.translated(envelope => {
    if (reasoning.trim()) envelope.result.thinkInfo = {content: reasoning};
    finish(envelope);
  }, text, query.from, query.to, "markdown");
}

module.exports = {streaming, translate, incomplete, invalid};
