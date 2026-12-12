import { Http } from './Http';
import { Logger } from '../common/Logger';
import { AppState } from '../model/AppState';

const TAG: string = 'Translate';
// AI 通道：pollinations 免费 GET（无密钥，默认模型；实测约 1 请求/15s 限频，
// 超频返回 402/429 → 自动走机翻兜底）
const AI_ENDPOINT: string = 'https://text.pollinations.ai/';
// 机翻兜底：mymemory 匿名接口（配额宽松但质量一般）
const MT_ENDPOINT: string = 'https://api.mymemory.translated.net/get?q={q}&langpair={from}|zh-CN';
const CACHE_TTL: number = 30 * 24 * 3600 * 1000;
const CACHE_MAX: number = 200;
const CHUNK_LIMIT: number = 450; // 单段字符上限（URL 编码后仍可安全放进 GET 查询串）

/**
 * 翻译（目标语言固定为简体中文）：
 * - **AI 优先**（pollinations 免费通道，质量优于机翻）；限频/网络失败自动回退 MyMemory
 * - 长文按句切分顺序翻译后拼接；任一分段两通道都失败 → 整体失败（返回空串，调用方保留原文）
 * - 结果缓存 30 天（同一内容反复出现零请求）；质量有限，调用方需标注"仅供参考"
 */
export class TranslateApi {
  static async translate(text: string, from: string): Promise<string> {
    const clean = text.trim();
    if (clean.length === 0) {
      return '';
    }
    const ck = `trans_v1|${clean.length}|${clean.substring(0, 60)}|${clean.substring(Math.max(0, clean.length - 40))}`;
    const raw = AppState.getString(ck, '');
    if (raw.length > 0) {
      try {
        const o = JSON.parse(raw) as Record<string, Object>;
        const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
        if (Date.now() - t < CACHE_TTL) {
          return typeof o['v'] === 'string' ? o['v'] as string : '';
        }
      } catch (e) {
        // 缓存损坏：重新翻译
      }
    }
    const chunks = TranslateApi.split(clean);
    let out = '';
    for (let i = 0; i < chunks.length; i++) {
      let part = await TranslateApi.ai(chunks[i], from);
      if (part.length === 0) {
        part = await TranslateApi.mt(chunks[i], from); // 机翻兜底
      }
      if (part.length === 0) {
        Logger.info(TAG, `translate chunk ${i} fail, abort`);
        return '';
      }
      out += part;
    }
    try {
      AppState.putString(ck, JSON.stringify({ 'v': out, '_t': Date.now() }));
      AppState.trimCache('trans_v1|', CACHE_MAX);
    } catch (e) {
      // 缓存失败不影响本次结果
    }
    return out;
  }

  // AI 通道：GET https://text.pollinations.ai/<prompt>，返回纯文本
  private static async ai(text: string, from: string): Promise<string> {
    const lang: string = from === 'ja' ? 'Japanese' : (from === 'ko' ? 'Korean' : 'English');
    const prompt: string =
      `Translate the following ${lang} text into Simplified Chinese. Output only the translation, no explanations:\n\n${text}`;
    const url: string = AI_ENDPOINT + encodeURIComponent(prompt);
    try {
      const res: string = await Http.getText(url, 8000, 20000);
      return TranslateApi.cleanAi(res);
    } catch (e) {
      // 402/429（限频）与网络失败都走兜底
      return '';
    }
  }

  // 清理 AI 输出：防御错误体、压平换行、去包裹引号与解释性前缀
  private static cleanAi(s: string): string {
    let t: string = s.trim();
    if (t.length === 0) {
      return '';
    }
    if (t.startsWith('{') || t.startsWith('<')) {
      return ''; // JSON/HTML 错误体：视为失败走兜底
    }
    t = t.split('\r').join('').split('\n').join(' ').trim();
    const pairs: string[][] = [['"', '"'], ['“', '”'], ['「', '」'], ['《', '》'], ['\'', '\'']];
    for (let i = 0; i < pairs.length; i++) {
      const a: string = pairs[i][0];
      const b: string = pairs[i][1];
      if (t.length > 2 && t.startsWith(a) && t.endsWith(b)) {
        t = t.substring(1, t.length - 1).trim();
      }
    }
    const prefixes: string[] = ['译文：', '翻译：', 'Translation:', 'Translated text:'];
    for (let i = 0; i < prefixes.length; i++) {
      if (t.startsWith(prefixes[i])) {
        t = t.substring(prefixes[i].length).trim();
      }
    }
    return t;
  }

  // 机翻兜底通道：mymemory
  private static async mt(text: string, from: string): Promise<string> {
    const url = MT_ENDPOINT.replace('{q}', encodeURIComponent(text)).replace('{from}', from);
    try {
      const res = await Http.getText(url, 6000, 12000);
      const d = JSON.parse(res) as Record<string, Object>;
      const rd = d['responseData'] as Record<string, Object> | null;
      if (rd === null || rd === undefined) {
        return '';
      }
      return typeof rd['translatedText'] === 'string' ? rd['translatedText'] as string : '';
    } catch (e) {
      Logger.info(TAG, `mt fail: ${(e as Error).message}`);
      return '';
    }
  }

  // 按句读切分为 ≤ CHUNK_LIMIT 的段；机翻场景段落换行可舍弃
  private static split(text: string): string[] {
    const out: string[] = [];
    let cur = '';
    for (let i = 0; i < text.length; i++) {
      const c = text.charAt(i);
      cur += c;
      if (cur.length >= CHUNK_LIMIT && (c === '。' || c === '！' || c === '？' || c === '.' || c === '!' || c === '?')) {
        out.push(cur.trim());
        cur = '';
      }
    }
    if (cur.trim().length > 0) {
      out.push(cur.trim());
    }
    return out;
  }
}
