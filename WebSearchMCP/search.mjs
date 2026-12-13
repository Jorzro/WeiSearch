import { realpathSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";

const searchAPIs = {
  baidu: {
    url: "https://qianfan.baidubce.com/v2/ai_search/web_search",
    body: query => ({
      messages: [{ role: "user", content: query }],
      search_source: "baidu_search_v2",
      edition: "standard",
      query_policy: { enable_rewrite: true },
      resource_type_filter: [{ type: "web", top_k: 16 }]
    }),
    rows: data => data?.references
  },
  tavily: {
    url: "https://api.tavily.com/search",
    body: query => ({ query, search_depth: "basic", max_results: 8, include_answer: false, include_raw_content: false }),
    rows: data => data?.results
  },
  bocha: {
    url: "https://api.bocha.cn/v1/web-search",
    body: query => ({ query, count: 8, summary: true }),
    rows: data => data?.data?.webPages?.value
  },
  brave: {
    url: "https://api.search.brave.com/res/v1/web/search",
    header: "X-Subscription-Token",
    params: query => {
      const params = { q: query, count: "8", country: "ALL", result_filter: "web", text_decorations: "false" };
      if (/\p{Script=Han}/u.test(query)) params.search_lang = "zh-hans";
      return params;
    },
    rows: data => data?.web?.results ?? (data?.type === "search" && !data.web ? [] : undefined)
  }
};

const requestTimeout = 12_000;

function createExaTransport(key) {
  const endpoint = new URL("https://mcp.exa.ai/mcp");
  const headers = { "x-api-key": key };
  const providerFetch = (input, options) => {
    const requested = new URL(input instanceof Request ? input.url : input);
    if (requested.origin !== endpoint.origin || requested.username || requested.password) {
      throw new Error("Unexpected provider endpoint");
    }
    return fetch(input, { ...options, redirect: "error" });
  };
  return new StreamableHTTPClientTransport(endpoint, { requestInit: { headers }, fetch: providerFetch });
}

function clean(value, limit) {
  if (Array.isArray(value)) value = value.filter(item => typeof item === "string").join(" ");
  if (typeof value !== "string") return "";
  const entities = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", nbsp: " ", "39": "'" };
  return value.slice(0, 16_000)
    .replace(/<\/?(?:em|strong|b|i|mark|span|br|p)\b[^>]*>/gi, " ")
    .replace(/&(#?)(amp|lt|gt|quot|apos|nbsp|39);/gi, (_, prefix, name) => entities[name.toLowerCase()])
    .replace(/\s+/g, " ").trim().slice(0, limit);
}

function cleanSnippet(value, title) {
  let snippet = clean(value, 4_000);
  while (snippet === title || snippet.startsWith(title + " ")) {
    snippet = snippet.slice(title.length).trimStart();
  }
  return snippet.replace(/^(?:---+|\*\*\*+)(?:\s+|$)/, "").slice(0, 1_200).trim();
}

function searchRows(value, depth = 0) {
  if (depth > 8 || !value) return [];
  if (typeof value === "string") return searchRows(parseToolJSON(value), depth + 1);
  if (typeof value !== "object") return [];
  if (Array.isArray(value)) return value.flatMap(item => searchRows(item, depth + 1));
  if (typeof (value.url ?? value.link) === "string") return [value];
  for (const field of ["results", "references", "web", "webPages", "data", "value", "items", "result", "web_results",
    "searchResults", "search_results", "output", "content", "text"]) {
    const rows = searchRows(value[field], depth + 1);
    if (rows.length) return rows;
  }
  return [];
}

function parseToolJSON(text) {
  const trimmed = text.trim().slice(0, 500_000);
  const fenced = trimmed.match(/^\x60{3}(?:json)?\s*([\s\S]+?)\x60{3}\s*$/i);
  try { return JSON.parse(fenced?.[1] ?? trimmed); } catch { return undefined; }
}

function textRows(text) {
  const parsed = parseToolJSON(text);
  if (parsed !== undefined) return searchRows(parsed);
  const trimmed = text.trim().slice(0, 500_000)
    .replace(/^(\s*(?:(?:[-*]|\d+[.)、])\s+)?)\*\*([^*\r\n]+?)\*\*[:：]?[ \t]*/gm,
      (_, prefix, label) => prefix + label.replace(/[:：]$/, "") + ": ");
  // Exa publishes one labelled block per result when structured results are absent.
  const labelled = [...trimmed.matchAll(
    /^[ \t]*(?:(?:[-*]|\d+[.)、])[ \t]+)?(?:Title|标题|名称)[:：][ \t]*(.+)\r?\n[ \t]*(?:URL|链接|网址)[:：][ \t]*(?:\[[^\]\n]*\]\()?(https?:\/\/[^\s)]+)\)?[ \t]*\r?\n?([\s\S]*?)(?=^[ \t]*(?:(?:[-*]|\d+[.)、])[ \t]+)?(?:Title|标题|名称)[:：]|$(?![\s\S]))/gim
  )];
  if (labelled.length) {
    return labelled.map(([, title, url, details]) => ({
      title, url,
      snippet: details.replace(/^[ \t]*(?:Published|Author|Source|发布日期)[:：].*\n?/gim, "")
        .replace(/^[ \t]*(?:Text|Highlights|Description|Snippet|摘要|内容)[:：][ \t]*/gim, "")
    }));
  }
  const linked = [...trimmed.matchAll(
    /^(?:[#>*\-]+\s*|\d+[.)、]\s*)*\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)[^\n]*\n?([\s\S]*?)(?=^(?:[#>*\-]+\s*|\d+[.)、]\s*)*\[[^\]\n]+\]\(https?:\/\/|$(?![\s\S]))/gm
  )];
  return linked.map(([, title, url, snippet]) => ({ title, url, snippet }));
}

export function decodeResults(reply) {
  const structured = searchRows(reply.structuredContent);
  const rows = structured.length ? structured : (reply.content ?? []).flatMap(item =>
    item.type === "text" && typeof item.text === "string" ? textRows(item.text) : []
  );
  return normalizeRows(rows);
}

function normalizeRows(rows) {
  const hits = new Map();
  for (const row of rows) {
    let url;
    try { url = new URL(row?.url ?? row?.link); } catch { continue; }
    if (!["https:", "http:"].includes(url.protocol) || url.username || url.password) continue;
    const title = clean(row.title ?? row.name, 260) || url.hostname;
    const snippet = cleanSnippet(row.summary || row.snippet || row.description || row.highlights || row.content || row.text, title);
    if (!hits.has(url.href)) hits.set(url.href, { title, url: url.href, snippet });
    if (hits.size === 16) break;
  }
  return [...hits.values()];
}

function errorKind(error) {
  const message = String(error?.message ?? "").slice(0, 500);
  const details = String(error?.code ?? "") + " " + message;
  const code = Number(error?.code);
  if ([401, 403, 216003].includes(code) || /\b(?:401|403|216003)\b|(?:invalid|missing|wrong) (?:api.?key|token)|InvalidHTTPAuthHeader|SUBSCRIPTION_TOKEN_(?:INVALID|MISSING)|authentication (?:error|failed)|unauthorized|forbidden|鉴权|认证失败|密钥无效/i.test(details)) return "auth";
  if ([402, 429, 432, 433, 434].includes(code) || /\b(?:402|429|432|433|434)\b|credits?|quota|rate.?limit|monthly.cap.reached|insufficient.balance|额度|余额|限流/i.test(details)) return "quota";
  if (error?.name === "TimeoutError" || /timed? ?out|timeout|超时/i.test(details)) return "timeout";
  if (/fetch failed|connection|ENOTFOUND|ECONN/i.test(message)) return "network";
  return "service";
}

function responseError(value) {
  const issue = value?.error ?? value;
  const code = issue?.code ?? issue?.error_code;
  if (code == null || [0, 200, "0", "200"].includes(code)) return undefined;
  return errorKind({ code, message: issue.message ?? issue.msg ?? issue.error_msg ?? issue.detail });
}

async function searchAPI(config, key, query) {
  try {
    const url = new URL(config.url);
    if (config.params) url.search = new URLSearchParams(config.params(query));
    const headers = { Accept: "application/json" };
    if (config.header) headers[config.header] = key;
    else headers.Authorization = "Bearer " + key;
    const body = config.body ? JSON.stringify(config.body(query)) : undefined;
    if (body) headers["Content-Type"] = "application/json";
    const reply = await fetch(url, {
      method: body ? "POST" : "GET", headers, body,
      redirect: "error",
      signal: AbortSignal.timeout(requestTimeout)
    });
    const data = await reply.json().catch(error => {
      if (error.name === "SyntaxError") return null;
      throw error;
    });
    const error = responseError(data);
    if (error && error !== "service") return { error };
    if (!reply.ok) return { error: errorKind({ code: reply.status, message: data?.message ?? data?.detail }) };
    if (error) return { error };
    const rows = config.rows(data);
    if (!Array.isArray(rows)) return { error: "format" };
    const hits = normalizeRows(rows);
    return rows.length && !hits.length ? { error: "format" } : { hits };
  } catch (error) {
    return { error: errorKind(error) };
  }
}

export function decodeToolResponse(response) {
  const text = (response.content ?? []).filter(item => item.type === "text" && typeof item.text === "string");
  const first = text[0]?.text ?? "";
  const envelopes = [response.structuredContent, ...text.map(item => parseToolJSON(item.text))];
  const error = envelopes.map(responseError).find(Boolean);
  if (error) return { error };
  const empty = /\b(?:no (?:web )?(?:search )?results|no matches)\b|未找到|没有搜索结果|暂无结果/i.test(first);
  if (response.isError) {
    return empty ? { hits: [] } : { error: errorKind(new Error(first)) };
  }
  const hits = decodeResults(response);
  if (hits.length || empty || response.content?.length === 0 && !response.structuredContent) return { hits };
  if (envelopes.some(data => Array.isArray(data) ||
      [data?.results, data?.references, data?.web?.results, data?.webPages?.value, data?.data?.webPages?.value].some(Array.isArray))) {
    return { hits };
  }
  return { error: "format" };
}

export async function runSearch({ provider, apiKey, query, version = "0.0.0" }) {
  if (!(provider === "exa" || Object.hasOwn(searchAPIs, provider)) || typeof query !== "string" ||
      !query.trim() || typeof apiKey !== "string" || !apiKey.trim()) return { error: "input" };
  const key = apiKey.trim();
  if (provider !== "exa") return searchAPI(searchAPIs[provider], key, query);
  const client = new Client({ name: "WeiSearch", version });
  const transport = createExaTransport(key);
  try {
    await client.connect(transport, { timeout: requestTimeout });
    const response = await client.callTool({
      name: "web_search_exa",
      arguments: { query, numResults: 8 }
    }, undefined, { timeout: requestTimeout });
    return decodeToolResponse(response);
  } catch (error) {
    return { error: errorKind(error) };
  } finally {
    await client.close().catch(() => {});
  }
}

let entryURL;
if (process.argv[1]) {
  try { entryURL = pathToFileURL(realpathSync(process.argv[1])).href; } catch { /* No file entry point. */ }
}
if (import.meta.url === entryURL) {
  const write = result => process.stdout.write(JSON.stringify(result), () => process.exit(0));
  const timer = setTimeout(() => write({ error: "timeout" }), 19_000);
  try {
    process.stdin.setEncoding("utf8");
    let input = "";
    for await (const chunk of process.stdin) {
      input += chunk;
      if (input.length > 32_768) throw new Error("Input is too large");
    }
    const result = await runSearch(JSON.parse(input));
    clearTimeout(timer);
    write(result);
  } catch {
    clearTimeout(timer);
    write({ error: "service" });
  }
}
