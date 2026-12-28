const service = require("./service");
const languages = ("auto en zh-Hans zh-Hant fr de ja ko es it pt pt-BR pt-PT ru ar id vi nl pl th tr sv uk bg cs da el et " +
  "fi he hi hu lt lv nb ro sk sl ms af bn bs ca fa fil hr is kk km kn lo ml mr my pa sr-Cyrl sr-Latn sw ta te ur yue").split(" ");
const codes = {"pt-BR": "pt", "pt-PT": "pt-pt"};
exports.supportLanguages = () => languages;
exports.translate = async function(query, finish) {
  const key = service.required("key", "an Azure Translator resource key");
  const region = String($option.region || "").trim();
  const headers = {"Ocp-Apim-Subscription-Key": key, "Content-Type": "application/json"};
  if (region) headers["Ocp-Apim-Subscription-Region"] = region;
  const target = service.code(query.to, codes);
  let url = "https://api.cognitive.microsofttranslator.com/translate?api-version=3.0&to=" + encodeURIComponent(target);
  if (query.from !== "auto") url += "&from=" + encodeURIComponent(service.code(query.from, codes));
  const response = await service.post(url, headers, [{Text: query.text}]);
  const item = response[0], translation = item && item.translations && item.translations[0];
  if (!translation) throw Error("Microsoft returned no translation.");
  const returned = translation.to?.toLowerCase() === target.toLowerCase() ? query.to : translation.to;
  service.translated(finish, translation.text, item.detectedLanguage ? item.detectedLanguage.language : query.from, returned);
};
