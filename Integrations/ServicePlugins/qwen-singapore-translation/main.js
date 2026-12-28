const chat = require("./chat-completion");
const thinking = require("./thinking");
const provider = {
  buildBody: thinking.chatBody("enable_thinking", ["qwen3.5-122b-a10b", "qwen3.5-27b"]),
  reviewFrame: thinking.reviewFrame,
  endpoint: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions",
  keyLabel: "a Singapore Model Studio API key",
  modelPattern: /^(?!qwen-mt(?:-|$))qwen[A-Za-z0-9._-]*$/i
};

exports.supportLanguages = chat.supportLanguages;
exports.translate = (query, finish) => chat.translate(provider, query, finish);
