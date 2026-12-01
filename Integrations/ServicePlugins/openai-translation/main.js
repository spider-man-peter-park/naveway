const service = require("./service");
exports.supportLanguages = () => service.modelLanguages;
exports.translate = async function(query, finish) {
  const key = service.required("key", "an OpenAI API key");
  const model = service.required("model", "a Chat Completions model ID");
  const response = await service.post("https://api.openai.com/v1/chat/completions",
    {"Authorization": "Bearer " + key, "Content-Type": "application/json"},
    {model, messages: [{role: "system", content: service.translationInstruction(query)}, {role: "user", content: query.text}]});
  const first = response.choices && response.choices[0];
  if (first && first.finish_reason === "length") throw Error("OpenAI reached the model output limit. Try a shorter passage.");
  service.translated(finish, first && first.message && first.message.content, query.from, query.to, "markdown");
};
