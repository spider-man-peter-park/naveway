const chat = require("./chat-completion");
const thinking = require("./thinking");
const provider = {
  buildBody: thinking.chatBody("thinking"),
  reviewFrame: thinking.reviewFrame,
  endpoint: "https://api.deepseek.com/chat/completions",
  keyLabel: "a DeepSeek API key",
  modelPattern: /^[A-Za-z0-9][A-Za-z0-9._-]*$/
};

exports.supportLanguages = chat.supportLanguages;
exports.translate = (query, finish) => chat.translate(provider, query, finish);
