const service = require("./service");
exports.supportLanguages = () => service.modelLanguages;
exports.translate = async function(query, finish) {
  const key = service.required("key", "an Anthropic API key");
  const model = service.required("model", "a Messages model ID");
  const response = await service.post("https://api.anthropic.com/v1/messages",
    {"x-api-key": key, "anthropic-version": "2023-06-01", "Content-Type": "application/json"},
    {model, max_tokens: 4096, system: service.translationInstruction(query), messages: [{role: "user", content: query.text}]});
  if (response.stop_reason === "max_tokens") throw Error("Claude reached the output limit. Try a shorter passage.");
  const text = (response.content || []).filter(block => block.type === "text").map(block => block.text).join("");
  service.translated(finish, text, query.from, query.to, "markdown");
};
