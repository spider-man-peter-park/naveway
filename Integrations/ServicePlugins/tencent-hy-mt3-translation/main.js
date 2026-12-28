"use strict";

const service = require("./service");

const endpoint = "https://tokenhub.tencentmaas.com/v1/api/translations";
const models = new Set(["hy-mt3-pro", "hy-mt3-plus", "hy-mt3-lite"]);
const unchanged = new Set("en fr de ja ko es it pt ru ar id vi nl pl th tr sv uk bg cs da el et fi he hi hu lt lv nb ro sk sl ms bn ca fa fil hr is kk km kn lo ml mr my pa sr sw ta te ur yue".split(" "));
const languageAliases = {"zh-Hans": "zh", "zh-Hant": "zh-TR", "en-GB": "en", "en-US": "en", "pt-BR": "pt", "pt-PT": "pt"};
const inputLimit = 16 * 1024;
const outputLimit = 32 * 1024;

function languageCode(language) {
  if (Object.prototype.hasOwnProperty.call(languageAliases, language)) return languageAliases[language];
  if (unchanged.has(language)) return language;
}

function overByteLimit(text, limit) {
  return text.length > limit || $data.fromUTF8(text).length > limit;
}

function requestFailure(status, failure, reason) {
  const code = failure?.code ?? failure?.type;
  if (status === 401 || status === 403) return "The provider denied the request. Check the API key and model access.";
  if (status === 429) return "The provider rate-limited the request. Try again later.";
  if (reason === "sensitive" || reason === "content_filter") return "The provider refused to translate this text.";
  if (reason === "length" || code === "context_length_exceeded" || code === "max_tokens_exceeded") {
    return "The provider reached a token limit before completing the translation.";
  }
  return "The provider did not complete the translation.";
}

async function translateBody(payload, key, cancelSignal) {
  let response;
  try {
    response = await $http.request({
      method: "POST", url: endpoint, timeout: 30,
      header: {"Authorization": "Bearer " + key, "Content-Type": "application/json"},
      body: payload, cancelSignal
    });
  } catch (error) {
    const permission = "This plugin has no HTTPS permission for that destination.";
    if (error?.message === permission) throw Error(permission);
    if (error?.code === -1001) throw Error("Tencent HY-MT3 timed out.");
    if (error?.code === -999) throw Error("Tencent HY-MT3 translation was canceled.");
    throw Error("The provider did not complete the translation.");
  }
  const status = response?.response?.statusCode;
  const frame = response?.data;
  const choice = Array.isArray(frame?.choices)
    ? frame.choices.find(item => item && (item.index === 0 || item.index === undefined))
    : undefined;
  const failure = frame?.error ?? choice?.error;
  const reason = choice?.finish_reason;
  if (!(status >= 200 && status < 300) || failure || reason !== "stop") {
    throw Error(requestFailure(status, failure, reason));
  }
  const text = choice?.message?.content;
  if (typeof text === "string" && overByteLimit(text, outputLimit)) {
    throw Error("Tencent HY-MT3 returned more than 32 KB of translated text.");
  }
  return text;
}

exports.supportLanguages = () => service.modelLanguages.filter(language => language === "auto" || languageCode(language));
exports.translate = async function(query, finish) {
  const key = service.required("key", "a Tencent TokenHub API key");
  const model = service.required("model", "a model ID");
  if (!models.has(model)) throw Error("Enter a valid model ID for the selected provider.");
  const source = languageCode(query.from);
  const target = languageCode(query.to);
  if (!target || (query.from !== "auto" && !source)) {
    throw Error("Select languages supported by Tencent HY-MT3 and choose a specific target language.");
  }
  if (source === target) throw Error("Choose a different source and target language.");
  if (typeof query.text !== "string" || !query.text.trim()) throw Error("Enter text to translate.");
  if (overByteLimit(query.text, inputLimit)) throw Error("Shorten the source text to 16 KB or less for Tencent HY-MT3.");

  const payload = {model, text: query.text, target, stream: false};
  if (source) payload.source = source;
  const translated = await translateBody(payload, key, query.cancelSignal);
  service.translated(finish, translated, source ? query.from : undefined, query.to);
};
