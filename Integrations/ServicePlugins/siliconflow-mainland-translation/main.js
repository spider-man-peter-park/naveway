const chat = require("./chat-completion");
const thinking = require("./thinking");
const provider = {
  buildBody: thinking.chatBody("enable_thinking"),
  reviewFrame: thinking.reviewFrame,
  endpoint: "https://api.siliconflow.cn/v1/chat/completions",
  keyLabel: "a Mainland China SiliconFlow API key",
  modelPattern: /^[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*)*(?::[A-Za-z0-9][A-Za-z0-9._-]*)?$/
};

exports.supportLanguages = chat.supportLanguages;
exports.translate = (query, finish) => chat.translate(provider, query, finish);
