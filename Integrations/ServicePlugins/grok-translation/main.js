const chat = require("./chat-completion");
const provider = {
  buildBody: require("./model-prompt").chatBody,
  endpoint: "https://api.x.ai/v1/chat/completions",
  keyLabel: "an xAI API key",
  modelPattern: /^[A-Za-z0-9][A-Za-z0-9._-]*$/
};

exports.supportLanguages = chat.supportLanguages;
exports.translate = (query, finish) => chat.translate(provider, query, finish);
