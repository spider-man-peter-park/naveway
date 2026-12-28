"use strict";

const service = require("./service");
const voices = {
  en: "en-US-JennyNeural", "en-US": "en-US-JennyNeural", "en-GB": "en-GB-SoniaNeural",
  "zh-Hans": "zh-CN-XiaoxiaoNeural", "zh-Hant": "zh-TW-HsiaoChenNeural", yue: "zh-HK-HiuMaanNeural",
  ja: "ja-JP-NanamiNeural", ko: "ko-KR-SunHiNeural", fr: "fr-FR-DeniseNeural", de: "de-DE-KatjaNeural",
  es: "es-ES-ElviraNeural", it: "it-IT-ElsaNeural", pt: "pt-BR-FranciscaNeural", "pt-BR": "pt-BR-FranciscaNeural",
  "pt-PT": "pt-PT-RaquelNeural", ru: "ru-RU-SvetlanaNeural", ar: "ar-SA-ZariyahNeural", nl: "nl-NL-ColetteNeural",
  pl: "pl-PL-ZofiaNeural", th: "th-TH-PremwadeeNeural", vi: "vi-VN-HoaiMyNeural", id: "id-ID-GadisNeural",
  hi: "hi-IN-SwaraNeural", tr: "tr-TR-EmelNeural", uk: "uk-UA-PolinaNeural", sv: "sv-SE-SofieNeural"
};
const escapeXML = text => text.replace(/[<>&"']/g, mark => ({"<":"&lt;", ">":"&gt;", "&":"&amp;", '"':"&quot;", "'":"&apos;"}[mark]));

exports.supportLanguages = () => Object.keys(voices);
exports.tts = async function(query, finish) {
  const key = service.required("key", "an Azure Speech resource key");
  const region = String($option.region || "").trim().toLowerCase() || "eastasia";
  if (!/^[a-z][a-z0-9]{0,31}$/.test(region)) throw Error("Enter an Azure Speech region identifier such as eastasia.");
  const text = query.text;
  if (typeof text !== "string" || !text.trim() || text.length > 4000 || /[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffe\uffff]/u.test(text)) {
    throw Error("Choose speech text of up to 4,000 characters without control characters.");
  }
  const voice = String($option.voice || "").trim() || (Object.hasOwn(voices, query.lang) ? voices[query.lang] : "");
  const locale = /^([a-z]{2,3}(?:-[A-Z][a-z]{3})?-(?:[A-Z]{2}|\d{3}))-[A-Za-z0-9]{1,48}(?::[A-Za-z0-9]{1,48})?Neural$/.exec(voice)?.[1];
  if (!locale) throw Error("Choose a supported Azure Speech language or enter a valid neural voice short name.");
  const host = region + ".tts.speech.microsoft.com";
  const body = `<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="${locale}"><voice name="${voice}">${escapeXML(text)}</voice></speak>`;
  const reply = await $http.request({method: "POST", url: "https://" + host + "/cognitiveservices/v1", cancelSignal: query.cancelSignal,
    header: {"Ocp-Apim-Subscription-Key": key, "Content-Type": "application/ssml+xml", "User-Agent": "Naveway",
      "X-Microsoft-OutputFormat": "audio-24khz-48kbitrate-mono-mp3"}, body});
  const status = reply?.response?.statusCode;
  if (status === 401 || status === 403) throw Error("Azure Speech rejected the key. Check the key and the resource region.");
  if (status !== 200) throw Error("Azure Speech could not synthesize the text.");
  const audio = reply?.rawData?.toBase64();
  if (reply?.response?.MIMEType !== "audio/mpeg" || typeof audio !== "string" || !audio.length) {
    throw Error("Azure Speech returned no MP3 audio.");
  }
  finish({result: {type: "base64", value: audio}});
};
