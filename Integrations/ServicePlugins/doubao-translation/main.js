const chat = require("./chat-completion");
const thinking = require("./thinking");
const provider = {
  buildBody: thinking.chatBody("thinking"),
  reviewFrame: thinking.reviewFrame,
  endpoint: "https://ark.cn-beijing.volces.com/api/v3/chat/completions",
  keyLabel: "a Volcengine Ark API key",
  modelPattern: /^[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*)*(?::[A-Za-z0-9][A-Za-z0-9._-]*)?$/
};

exports.supportLanguages = chat.supportLanguages;
exports.translate = (query, finish) => chat.translate(provider, query, finish);
