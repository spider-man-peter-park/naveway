"use strict";

const chat = require("./chat-completion");

exports.supportLanguages = chat.supportLanguages;
exports.translate = async (query, finish) => {
  const resource = String($option.resource || "").trim().toLowerCase().replace(/^https:\/\//, "").replace(/\/$/, "");
  if (!/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.(?:openai|services\.ai)\.azure\.com$/.test(resource)) {
    throw Error("Enter the Azure OpenAI or Microsoft Foundry resource hostname.");
  }
  return chat.translate({
    buildBody: require("./model-prompt").chatBody,
    endpoint: "https://" + resource + "/openai/v1/chat/completions",
    keyLabel: "an Azure OpenAI resource key",
    modelPattern: /^[A-Za-z0-9][A-Za-z0-9._-]*$/
  }, query, finish);
};
