const service = require("./service");
exports.supportLanguages = () => service.languages;
exports.translate = async function(query, finish) {
  const key = service.required("key", "an Azure Translator resource key");
  const region = String($option.region || "").trim();
  const headers = {"Ocp-Apim-Subscription-Key": key, "Content-Type": "application/json"};
  if (region) headers["Ocp-Apim-Subscription-Region"] = region;
  let url = "https://api.cognitive.microsofttranslator.com/translate?api-version=3.0&to=" + encodeURIComponent(query.to);
  if (query.from !== "auto") url += "&from=" + encodeURIComponent(query.from);
  const response = await service.post(url, headers, [{Text: query.text}]);
  const item = response[0], translation = item && item.translations && item.translations[0];
  if (!translation) throw Error("Microsoft returned no translation.");
  service.translated(finish, translation.text, item.detectedLanguage ? item.detectedLanguage.language : query.from, translation.to);
};
