import xml from '@ohos.xml';
import util from '@ohos.util';
import { Site, Movie, TypeClass, VideoPage, PlayGroup, Episode } from '../model/Models';
import { ConfigParser } from './ConfigParser';
import { Http } from './Http';
import { Logger } from '../common/Logger';
import { Html } from '../common/Html';
import { MovieMeta } from '../common/MovieMeta';

const TAG: string = 'CmsXmlApi';

class XmlParseState {
  page: VideoPage = new VideoPage();
  pendingAttrs: string[] = [];
  stack: string[] = [];
  curMovie: Movie | null = null;
  curGroups: PlayGroup[] = [];
  curDdFlag: string = '';
  innerTag: string = '';
  innerText: string = '';
  curTyId: string = '';
  done: boolean = false;

  takeAttrs(): Map<string, string> {
    const map = new Map<string, string>();
    for (let i = 0; i + 1 < this.pendingAttrs.length; i += 2) {
      map.set(this.pendingAttrs[i], this.pendingAttrs[i + 1]);
    }
    this.pendingAttrs = [];
    return map;
  }
}

export class CmsXmlApi {
  private static join(api: string, query: string): string {
    if (api.indexOf('?') >= 0) {
      return `${api}&${query}`;
    }
    return `${api}?${query}`;
  }

  static listUrl(site: Site, tid: string, page: number): string {
    const q = tid.length > 0 ? `ac=videolist&t=${tid}&pg=${page}` : `ac=videolist&pg=${page}`;
    return CmsXmlApi.join(site.api, q);
  }

  // 老接口 ac=list：含 <class><ty id> 分类表
  static listUrlRaw(site: Site): string {
    return CmsXmlApi.join(site.api, 'ac=list');
  }

  // 解析 ac=list XML 的分类表：<class><ty id="1">电影</ty>...</class>
  static parseClasses(text: string): TypeClass[] {
    const out: TypeClass[] = [];
    const head = text.substring(0, 600).toLowerCase();
    if (head.indexOf('<!doctype') >= 0 || head.indexOf('<html') >= 0) {
      throw new Error('接口返回的是网页而非数据');
    }
    const textEncoder = new util.TextEncoder();
    const bytes = textEncoder.encodeInto(text);
    const parser = new xml.XmlPullParser(bytes.buffer as object as ArrayBuffer, 'UTF-8');
    let curId = '';
    let curPid = '';
    let curName = '';
    let inTy = false;
    const onToken = (eventType: xml.EventType, value: xml.ParseInfo): boolean => {
      try {
        if (eventType === xml.EventType.START_TAG) {
          if (value.getName() === 'ty') {
            // 属性回调先于 START_TAG 触发（curId 已就位），此处不能重置 curId
            inTy = true;
            curName = '';
          }
        } else if (eventType === xml.EventType.TEXT || eventType === xml.EventType.CDSECT) {
          if (inTy) {
            curName += value.getText();
          }
        } else if (eventType === xml.EventType.END_TAG) {
          if (value.getName() === 'ty') {
            inTy = false;
            const tc = new TypeClass(curId.length > 0 ? curId : `${out.length + 1}`, curName.trim());
            tc.typePid = curPid;
            out.push(tc);
            curId = ''; // 收尾重置，避免影响无 id 的下一个节点
            curPid = '';
          }
        }
      } catch (e) {
        // 单节点异常忽略
      }
      return true;
    };
    const options: xml.ParseOptions = {
      supportDoctype: true,
      ignoreNameSpace: true,
      attributeValueCallbackFunction: (name: string, val: string): boolean => {
        if (name === 'id') {
          curId = val;
        }
        if (name === 'type_pid' || name === 'pid') {
          curPid = val;
        }
        return true;
      },
      tokenValueCallbackFunction: onToken
    };
    try {
      parser.parseXml(options);
    } catch (e) {
      Logger.error(TAG, `parseClasses failed: ${(e as Error).message}`);
    }
    return out.filter((c: TypeClass) => c.typeName.length > 0);
  }

  static detailUrl(site: Site, id: string): string {
    return CmsXmlApi.join(site.api, `ac=videolist&ids=${id}`);
  }

  static searchUrl(site: Site, wd: string, page: number): string {
    return CmsXmlApi.join(site.api, `ac=videolist&wd=${encodeURIComponent(wd)}&pg=${page}`);
  }

  static async fetchPage(url: string, siteKey: string): Promise<VideoPage> {
    const text = await Http.getText(url);
    return CmsXmlApi.parseXml(text, siteKey);
  }

  static parseXml(text: string, siteKey: string): VideoPage {
    // 内容嗅探到 < 开头但实际是网页（拦截页/错误页）时明确报错，交由上层切换源
    const head = text.substring(0, 600).toLowerCase();
    if (head.indexOf('<!doctype') >= 0 || head.indexOf('<html') >= 0) {
      Logger.error(TAG, `html response: ${CmsXmlApi.snippet(text)}`);
      throw new Error('接口返回的是网页而非数据（可能被网络拦截或源已失效）');
    }
    const state = new XmlParseState();
    const textEncoder = new util.TextEncoder();
    const bytes = textEncoder.encodeInto(text);
    const parser = new xml.XmlPullParser(bytes.buffer as object as ArrayBuffer, 'UTF-8');

    const onAttr = (name: string, value: string): boolean => {
      state.pendingAttrs.push(name);
      state.pendingAttrs.push(value);
      return true;
    };

    const startTag = (name: string, info: xml.ParseInfo): void => {
      const attrs = state.takeAttrs();
      if (name === 'ty') {
        state.curTyId = attrs.get('id') ?? '';
      } else if (name === 'list') {
        state.page.page = Number(attrs.get('page') ?? '1');
        state.page.pageCount = Number(attrs.get('pagecount') ?? '1');
        state.page.total = Number(attrs.get('total') ?? '0');
        if (isNaN(state.page.page)) {
          state.page.page = 1;
        }
        if (isNaN(state.page.pageCount)) {
          state.page.pageCount = 1;
        }
      } else if (name === 'video') {
        state.curMovie = new Movie();
        state.curMovie.siteKey = siteKey;
        state.curGroups = [];
      } else if (name === 'dd') {
        state.curDdFlag = attrs.get('flag') ?? '';
      }
      state.stack.push(name);
      state.innerTag = name;
      state.innerText = '';
    };

    const endTag = (name: string): void => {
      const textValue = state.innerText.trim();
      const m = state.curMovie;
      if (name === 'ty') {
        if (textValue.length > 0) {
          state.page.classes.push(new TypeClass(state.curTyId, textValue));
        }
        state.curTyId = '';
      } else if (name === 'dd') {
        const group = new PlayGroup();
        group.from = state.curDdFlag.length > 0 ? state.curDdFlag : '默认';
        const items = textValue.split('#');
        for (let i = 0; i < items.length; i++) {
          const item = items[i].trim();
          if (item.length === 0) {
            continue;
          }
          const idx = item.indexOf('$');
          if (idx > 0) {
            group.episodes.push(new Episode(item.substring(0, idx).trim(), item.substring(idx + 1).trim()));
          } else {
            group.episodes.push(new Episode(`第${i + 1}集`, item));
          }
        }
        if (group.episodes.length > 0) {
          state.curGroups.push(group);
        }
        state.curDdFlag = '';
      } else if (name === 'video') {
        if (m !== null) {
          if (state.curGroups.length > 0) {
            const froms: string[] = [];
            const urls: string[] = [];
            for (let g = 0; g < state.curGroups.length; g++) {
              const grp = state.curGroups[g];
              froms.push(grp.from);
              const eps: string[] = [];
              for (let e = 0; e < grp.episodes.length; e++) {
                eps.push(`${grp.episodes[e].name}$${grp.episodes[e].url}`);
              }
              urls.push(eps.join('#'));
            }
            m.playFrom = froms.join('$$$');
            m.playUrl = urls.join('$$$');
          }
          state.page.list.push(m);
        }
        state.curMovie = null;
        state.curGroups = [];
      } else if (m !== null) {
        CmsXmlApi.assignField(m, name, textValue);
      }
      if (state.stack.length > 0 && state.stack[state.stack.length - 1] === name) {
        state.stack.pop();
      }
      if (state.stack.length > 0) {
        state.innerTag = state.stack[state.stack.length - 1];
      } else {
        state.innerTag = '';
      }
      state.innerText = '';
    };

    const onToken = (eventType: xml.EventType, value: xml.ParseInfo): boolean => {
      try {
        if (eventType === xml.EventType.START_TAG) {
          startTag(value.getName(), value);
        } else if (eventType === xml.EventType.END_TAG) {
          endTag(value.getName());
        } else if (eventType === xml.EventType.TEXT || eventType === xml.EventType.CDSECT) {
          state.innerText += value.getText();
        } else if (eventType === xml.EventType.END_DOCUMENT) {
          state.done = true;
        }
      } catch (e) {
        Logger.error(TAG, `token error: ${(e as Error).message}`);
      }
      return true;
    };

    const options: xml.ParseOptions = {
      supportDoctype: true,
      ignoreNameSpace: true,
      attributeValueCallbackFunction: onAttr,
      tokenValueCallbackFunction: onToken
    };
    try {
      parser.parseXml(options);
    } catch (e) {
      const msg = (e as Error).message;
      Logger.error(TAG, `parseXml failed: ${msg} | content: ${CmsXmlApi.snippet(text)}`);
      // 没解析出任何数据时视为失败，让上层继续尝试其他源
      if (state.page.list.length === 0) {
        throw new Error(`XML 解析失败: ${msg}`);
      }
    }
    return state.page;
  }

  // 诊断用：截取响应开头，换行转义
  private static snippet(text: string): string {
    return text.substring(0, 120).split('\n').join('\\n').split('\r').join('');
  }

  private static assignField(m: Movie, tag: string, value: string): void {
    if (value.length === 0) {
      return;
    }
    switch (tag) {
      case 'id':
        if (m.vodId.length === 0) {
          m.vodId = value;
        }
        break;
      case 'name':
        if (m.name.length === 0) {
          m.name = value;
        }
        break;
      case 'pic':
        m.pic = value;
        break;
      case 'note':
        m.remarks = value.trim();
        break;
      case 'actor':
        m.actor = Html.toText(value);
        break;
      case 'director':
        m.director = Html.toText(value);
        break;
      case 'year':
        m.year = value;
        break;
      case 'area':
        m.area = value;
        break;
      case 'type':
        if (m.typeName.length === 0) {
          m.typeName = value;
        }
        break;
      case 'state':
        if (m.remarks.length === 0) {
          m.remarks = value;
        }
        break;
      case 'last':
        m.updateMs = MovieMeta.timeMs(value);
        break;
      case 'pubdate':
        m.pubMs = MovieMeta.timeMs(value);
        break;
      case 'content':
        m.content = Html.toText(value);
        break;
      default:
        break;
    }
  }
}
