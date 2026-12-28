"use strict";

const tencent = require("./tencent-cloud");
const crypto = require("./crypto-js");
const provider = {product: "tts", action: "TextToVoice", version: "2019-08-23"};

const mandarin = ["zh-Hans", "zh-Hant"];
const english = ["en", "en-US", "en-GB"];
const cantonese = ["yue"];
const standardRates = [8000, 16000];
const voices = {
  101001: {languages: mandarin, rates: standardRates},
  101050: {languages: english, rates: standardRates},
  101019: {languages: cantonese, rates: standardRates},
  501000: {languages: [...mandarin, ...english], rates: [...standardRates, 24000]}
};

function selectedVoice(language) {
  const choice = String($option.voice || "auto");
  if (choice !== "auto") return choice;
  if (mandarin.includes(language)) return "101001";
  if (english.includes(language)) return "101050";
  if (cantonese.includes(language)) return "101019";
}

function voiceByID(id) {
  return Object.prototype.hasOwnProperty.call(voices, id) ? voices[id] : undefined;
}

const synthesisError = "Tencent Cloud Text-to-Speech could not synthesize this text.";
const timeoutError = "Tencent Cloud Text-to-Speech timed out.";
const lengthError = "Shorten the text to 150 Chinese characters or 500 English characters.";

function providerError(code, status) {
  if (status === 401 || status === 403 || /^(AuthFailure|UnauthorizedOperation)(\.|$)/.test(code)) {
    return "Tencent Cloud Text-to-Speech denied the request. Check your credentials and service permissions.";
  }
  if (status === 408 || status === 504) return timeoutError;
  if (status === 429 || /^RequestLimitExceeded(\.|$)/.test(code)) return "Tencent Cloud Text-to-Speech rate-limited the request.";
  if (code.endsWith(".TextTooLong")) return lengthError;
  if (code === "InvalidParameterValue.AppIdNotRegistered" || /^(ResourceUnavailable|ResourcesSoldOut)(\.|$)/.test(code)) {
    return "Check Tencent Cloud Text-to-Speech service activation and available quota.";
  }
  return synthesisError;
}

async function synthesize(payload, credentials, cancelSignal) {
  let reply;
  try {
    reply = await tencent.request(provider, JSON.stringify(payload), credentials, cancelSignal);
  } catch (error) {
    const permission = "This plugin has no HTTPS permission for that destination.";
    if (error?.message === permission) throw Error(permission);
    if (error?.code === -1001) throw Error(timeoutError);
    if (error?.code === -999) throw Error("Tencent Cloud Text-to-Speech was canceled.");
    throw Error(synthesisError);
  }
  const status = reply?.response?.statusCode;
  const result = reply?.data?.Response;
  if (!(status >= 200 && status < 300) || result?.Error) {
    const code = typeof result?.Error?.Code === "string" ? result.Error.Code : "";
    throw Error(providerError(code, status));
  }
  return result;
}

function isAudio(value, codec) {
  if (typeof value !== "string" || value.length < 16 ||
      value.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(value)) return false;
  const header = crypto.enc.Base64.parse(value.slice(0, 16)).toString();
  if (codec === "wav") return header.startsWith("52494646") && header.slice(16, 24) === "57415645";
  return /^(494433|ff[e-f])/.test(header);
}

exports.supportLanguages = () => voiceByID($option.voice)?.languages ?? [...mandarin, ...english, ...cantonese];
exports.tts = async function(query, finish) {
  const credentials = tencent.credentials();
  const text = query.text;
  if (typeof text !== "string" || !text.trim()) throw Error("Enter text to speak.");
  const characters = Array.from(text);
  if (characters.length > 500 || characters.filter(character => character.codePointAt(0) > 127).length > 150) {
    throw Error(lengthError);
  }

  const choice = selectedVoice(query.lang);
  const voice = voiceByID(choice);
  if (!voice?.languages.includes(query.lang)) throw Error("Choose a Tencent Cloud voice that supports the speech language.");
  const sampleRate = Number($option.sampleRate || 16000);
  if (!voice.rates.includes(sampleRate)) throw Error("Choose a sample rate supported by the selected Tencent Cloud voice.");
  const codec = String($option.audioFormat || "wav");
  if (codec !== "wav" && codec !== "mp3") throw Error("Choose WAV or MP3 for Tencent Cloud Text-to-Speech.");

  const payload = {
    Text: text,
    SessionId: crypto.lib.WordArray.random(16).toString(),
    VoiceType: Number(choice),
    PrimaryLanguage: english.includes(query.lang) ? 2 : 1,
    SampleRate: sampleRate,
    Codec: codec
  };
  const result = await synthesize(payload, credentials, query.cancelSignal);
  if (result?.SessionId !== payload.SessionId || !isAudio(result.Audio, codec)) {
    throw Error("Tencent Cloud Text-to-Speech returned invalid or unexpected audio.");
  }
  finish({result: {type: "base64", value: result.Audio}});
};
