const service = require("./service");
exports.supportLanguages = () => service.modelLanguages;
exports.translate = async function(query, finish) {
  const key = service.required("key", "a Gemini API key");
  const model = service.required("model", "a Gemini model ID").replace(/^models\//, "");
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(model)) throw Error("Enter a valid Gemini model ID.");
  const response = await service.post("https://generativelanguage.googleapis.com/v1beta/models/" + model + ":generateContent",
    {"x-goog-api-key": key, "Content-Type": "application/json"},
    {systemInstruction: {parts: [{text: service.translationInstruction(query)}]}, contents: [{role: "user", parts: [{text: query.text}]}]});
  const first = response.candidates && response.candidates[0];
  if (first && first.finishReason === "MAX_TOKENS") throw Error("Gemini reached the output limit. Try a shorter passage.");
  const parts = first && first.content && first.content.parts;
  const text = (parts || []).filter(part => !part.thought && typeof part.text === "string").map(part => part.text).join("");
  service.translated(finish, text, query.from, query.to, "markdown");
};
