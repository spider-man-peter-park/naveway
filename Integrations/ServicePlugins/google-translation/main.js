const service = require("./service");
const codes = {"zh-Hans": "zh-CN", "zh-Hant": "zh-TW"};
const languages = ("auto en zh-Hans zh-Hant fr de ja ko es it pt pt-BR pt-PT ru ar id vi nl pl th tr sv uk bg cs da el et " +
  "fi he hi hu lt lv ro sk sl ms af bn bs ca fa fil hr is kk km kn lo ml mr my pa sa sr sw ta te ur yue").split(" ");
exports.supportLanguages = () => languages;
exports.translate = async function(query, finish) {
  const key = service.required("key", "a Google Cloud Translation API key");
  const body = {q: query.text, target: service.code(query.to, codes), format: "text"};
  if (query.from !== "auto") body.source = service.code(query.from, codes);
  const response = await service.post("https://translation.googleapis.com/language/translate/v2",
    {"X-Goog-Api-Key": key, "Content-Type": "application/json"}, body);
  const result = response.data && response.data.translations && response.data.translations[0];
  if (!result) throw Error("Google returned no translation.");
  service.translated(finish, service.plain(result.translatedText), service.nativeCode(result.detectedSourceLanguage || body.source, codes), query.to);
};
