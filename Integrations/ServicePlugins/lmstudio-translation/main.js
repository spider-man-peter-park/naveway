"use strict";

const service = require("./service");
const local = require("./local-model");

const token = () => String($option.key || "").trim();

exports.supportLanguages = local.supportLanguages;
exports.pluginValidate = async function(finish) {
  const model = service.required("model", "a model ID");
  const models = await local.listModels(local.baseURL(1234) + "/v1/models", token());
  if (!Array.isArray(models?.data)) throw Error("LM Studio returned an invalid model list.");
  if (!models.data.some(entry => entry?.id === model)) throw Error("Choose a model listed by your LM Studio server.");
  finish({result: true});
};
exports.translate = async (query, finish) => local.translate(local.baseURL(1234), query, finish, token);
