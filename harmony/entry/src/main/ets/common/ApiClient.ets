/**
 * 统一 HTTP 客户端：所有请求都发往云端 Spring Boot（默认 8081）。
 * 鸿蒙端不直接访问 Python 推理服务，也不直接访问数据库。
 */
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { ApiResult, DetectionRecord, DetectDetailData, LoginData, IssueDetailData, PageData, RoadIssue,
  UserInfo, WorkOrder, WorkOrderDetailData, RiskAssessment, CameraDevice, StatsOverview,
  KnowledgeDocument, KnowledgeHit, KnowledgeStats } from '../model/Types';

const DEFAULT_BASE_URL: string = 'http://192.168.10.3:8081';
const PREF_NAME: string = 'luan_store';

let baseUrl: string = DEFAULT_BASE_URL;
let token: string = '';
let pref: preferences.Preferences | null = null;

/** 全局单例，供页面读取 */
export class Session {
  static user: UserInfo | null = null;
}

/** 在 EntryAbility.onCreate 中调用一次，初始化本地配置存储 */
export function initStore(context: common.Context): void {
  try {
    pref = preferences.getPreferencesSync(context, { name: PREF_NAME });
    const saved: string = pref.getSync('baseUrl', DEFAULT_BASE_URL) as string;
    if (saved.length > 0) {
      baseUrl = saved;
    }
    token = pref.getSync('token', '') as string;
  } catch (e) {
    const err = e as BusinessError;
    console.error('initStore failed: ' + err.message);
  }
}

export function getBaseUrl(): string {
  return baseUrl;
}

export function setBaseUrl(url: string): void {
  let v: string = url.trim();
  if (v.endsWith('/')) {
    v = v.substring(0, v.length - 1);
  }
  baseUrl = v;
  if (pref !== null) {
    pref.putSync('baseUrl', v);
    pref.flush();
  }
}

export function getToken(): string {
  return token;
}

export function saveToken(t: string): void {
  token = t;
  if (pref !== null) {
    pref.putSync('token', t);
    pref.flush();
  }
}

export function clearToken(): void {
  token = '';
  Session.user = null;
  if (pref !== null) {
    pref.putSync('token', '');
    pref.flush();
  }
}

export function isLoggedIn(): boolean {
  return token.length > 0;
}

/** 后端返回的相对图片地址转成可加载的完整地址 */
export function imageUrl(relative: string): string {
  if (relative === null || relative === undefined || relative.length === 0) {
    return '';
  }
  if (relative.startsWith('http')) {
    return relative;
  }
  return baseUrl + relative;
}

function authHeader(json: boolean): Record<string, string> {
  const withToken: boolean = token.length > 0;
  if (json && withToken) {
    const h: Record<string, string> = {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer ' + token
    };
    return h;
  }
  if (json) {
    const h: Record<string, string> = { 'Content-Type': 'application/json' };
    return h;
  }
  if (withToken) {
    const h: Record<string, string> = { 'Authorization': 'Bearer ' + token };
    return h;
  }
  const empty: Record<string, string> = {};
  return empty;
}

async function send(method: http.RequestMethod, path: string, body: string | null,
  extHeader: Record<string, string> | null): Promise<string> {
  const req = http.createHttp();
  const header: Record<string, string> = extHeader !== null ? extHeader : authHeader(true);
  const opt: http.HttpRequestOptions = {
    method: method,
    header: header,
    connectTimeout: 8000,
    readTimeout: 30000
  };
  if (body !== null) {
    opt.extraData = body;
  }
  try {
    const resp = await req.request(baseUrl + path, opt);
    const text: string = resp.result as string;
    if (resp.responseCode !== 200) {
      throw new Error('HTTP ' + resp.responseCode + '：' + text);
    }
    return text;
  } catch (e) {
    const err = e as BusinessError;
    throw new Error(err.message !== undefined && err.message.length > 0 ? err.message : '网络请求失败，请检查服务器地址');
  } finally {
    req.destroy();
  }
}

function unwrap<T>(text: string): T {
  const res = JSON.parse(text) as ApiResult<T>;
  if (res.code !== 0) {
    throw new Error(res.msg);
  }
  return res.data;
}

export async function getJson<T>(path: string): Promise<T> {
  const text: string = await send(http.RequestMethod.GET, path, null, null);
  return unwrap<T>(text);
}

export async function postJson<T>(path: string, body: string): Promise<T> {
  const text: string = await send(http.RequestMethod.POST, path, body, null);
  return unwrap<T>(text);
}

// ---------- 业务接口 ----------

export async function login(username: string, password: string): Promise<LoginData> {
  const payload: Record<string, string> = { 'username': username, 'password': password };
  const body: string = JSON.stringify(payload);
  const data: LoginData = await postJson<LoginData>('/api/auth/login', body);
  saveToken(data.token);
  return data;
}

export async function me(): Promise<UserInfo> {
  const u: UserInfo = await getJson<UserInfo>('/api/auth/me');
  Session.user = u;
  return u;
}

export async function detect(uri: string): Promise<DetectionRecord> {
  const url: string = baseUrl + '/api/detect';
  const authorization: string = 'Bearer ' + token;
  const file: fileIo.File = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
  let bodyU8: Uint8Array;
  try {
    const stat: fileIo.Stat = await fileIo.stat(file.fd);
    const size: number = stat.size;
    const buf: ArrayBuffer = new ArrayBuffer(size);
    await fileIo.read(file.fd, buf);

    const boundary: string = '----LuanBoundary' + Date.now().toString();
    const enc = new util.TextEncoder();
    const head: string = '--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="file"; filename="road.jpg"\r\n' +
      'Content-Type: image/jpeg\r\n\r\n';
    const tail: string = '\r\n--' + boundary + '--\r\n';
    const headU8: Uint8Array = enc.encodeInto(head);
    const tailU8: Uint8Array = enc.encodeInto(tail);

    bodyU8 = new Uint8Array(headU8.length + size + tailU8.length);
    bodyU8.set(headU8, 0);
    bodyU8.set(new Uint8Array(buf), headU8.length);
    bodyU8.set(tailU8, headU8.length + size);

    const req = http.createHttp();
    const header: Record<string, string> = {
      'Content-Type': 'multipart/form-data; boundary=' + boundary,
      'Authorization': authorization
    };
    const opt: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: header,
      extraData: bodyU8.buffer as ArrayBuffer,
      connectTimeout: 10000,
      readTimeout: 60000
    };
    try {
      const resp = await req.request(url, opt);
      const text: string = resp.result as string;
      if (resp.responseCode !== 200) {
        throw new Error('检测失败 HTTP ' + resp.responseCode + '：' + text);
      }
      return unwrap<DetectionRecord>(text);
    } finally {
      req.destroy();
    }
  } finally {
    await fileIo.close(file);
  }
}

export async function detectPage(page: number, size: number): Promise<PageData<DetectionRecord>> {
  return await getJson<PageData<DetectionRecord>>('/api/detect?page=' + page + '&size=' + size);
}

export async function detectDetail(id: string): Promise<DetectDetailData> {
  return await getJson<DetectDetailData>('/api/detect/' + id);
}

export async function reportIssue(recordId: string, title: string, description: string, location: string): Promise<RoadIssue> {
  const payload: Record<string, Object> = {
    'title': title,
    'description': description,
    'location': location
  };
  if (recordId !== null && recordId !== undefined && recordId.length > 0) {
    payload['recordId'] = recordId;
  }
  const body: string = JSON.stringify(payload as Object);
  return await postJson<RoadIssue>('/api/issues', body);
}

export async function myIssues(): Promise<PageData<RoadIssue>> {
  return await getJson<PageData<RoadIssue>>('/api/issues?page=1&size=50');
}

export async function issueDetail(id: string): Promise<IssueDetailData> {
  return await getJson<IssueDetailData>('/api/issues/' + id);
}

export async function myOrders(): Promise<PageData<WorkOrder>> {
  return await getJson<PageData<WorkOrder>>('/api/orders?page=1&size=50');
}

export async function orderDetail(id: string): Promise<WorkOrderDetailData> {
  return await getJson<WorkOrderDetailData>('/api/orders/' + id);
}

export async function assessIssue(id: string): Promise<RiskAssessment> {
  return await postJson<RiskAssessment>('/api/issues/' + id + '/assess', '{}');
}

/** 按状态过滤工单（all 或不传表示全部） */
export async function orders(status: string): Promise<PageData<WorkOrder>> {
  let path: string = '/api/orders?page=1&size=50';
  if (status !== null && status !== undefined && status.length > 0 && status !== 'all') {
    path = path + '&status=' + status;
  }
  return await getJson<PageData<WorkOrder>>(path);
}

/** 接单：维修人员开始处置 */
export async function startOrder(id: string): Promise<WorkOrder> {
  return await postJson<WorkOrder>('/api/orders/' + id + '/start', '{}');
}

/**
 * 提交维修结果：上传维修后现场照片 + 说明，后端立即调用模型复核。
 */
export async function submitRepair(id: string, uri: string, remark: string): Promise<WorkOrder> {
  const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const stat = fileIo.statSync(file.fd);
    const size: number = stat.size;
    const buf = new ArrayBuffer(size);
    fileIo.readSync(file.fd, buf);

    const boundary: string = '----LuanBoundary' + Date.now().toString();
    const enc = new util.TextEncoder();
    const head: string = '--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="remark"\r\n\r\n' + remark + '\r\n' +
      '--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="file"; filename="repair.jpg"\r\n' +
      'Content-Type: image/jpeg\r\n\r\n';
    const tail: string = '\r\n--' + boundary + '--\r\n';
    const headU8: Uint8Array = enc.encodeInto(head);
    const tailU8: Uint8Array = enc.encodeInto(tail);

    const bodyU8 = new Uint8Array(headU8.length + size + tailU8.length);
    bodyU8.set(headU8, 0);
    bodyU8.set(new Uint8Array(buf), headU8.length);
    bodyU8.set(tailU8, headU8.length + size);

    const req = http.createHttp();
    const header: Record<string, string> = {
      'Content-Type': 'multipart/form-data; boundary=' + boundary,
      'Authorization': 'Bearer ' + token
    };
    const opt: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: header,
      extraData: bodyU8.buffer as ArrayBuffer,
      connectTimeout: 10000,
      readTimeout: 60000
    };
    try {
      const resp = await req.request(baseUrl + '/api/orders/' + id.toString() + '/submit-repair', opt);
      const text: string = resp.result as string;
      if (resp.responseCode !== 200) {
        throw new Error('提交失败 HTTP ' + resp.responseCode.toString() + '：' + text);
      }
      return unwrap<WorkOrder>(text);
    } finally {
      req.destroy();
    }
  } finally {
    fileIo.closeSync(file);
  }
}

/** 人工复检（管理员）：通过后工单终止，驳回则退回维修 */
export async function manualReview(id: string, pass: boolean, remark: string): Promise<WorkOrder> {
  const payload: Record<string, Object> = { 'pass': pass, 'remark': remark };
  const body: string = JSON.stringify(payload as Object);
  return await postJson<WorkOrder>('/api/orders/' + id + '/manual-review', body);
}

export async function statsOverview(): Promise<StatsOverview> {
  return await getJson<StatsOverview>('/api/stats/overview');
}

export async function repairers(): Promise<UserInfo[]> {
  return await getJson<UserInfo[]>('/api/users?role=repairer');
}

export async function reviewIssue(id: string, pass: boolean, remark: string): Promise<RoadIssue> {
  const body: string = JSON.stringify({ 'pass': pass, 'remark': remark } as Record<string, Object>);
  return await postJson<RoadIssue>('/api/issues/' + id + '/review', body);
}

export async function assignIssue(id: string, assigneeId: string, deadlineHours: number): Promise<WorkOrder> {
  const body: string = JSON.stringify({
    'assigneeId': assigneeId,
    'deadlineHours': deadlineHours
  } as Record<string, Object>);
  return await postJson<WorkOrder>('/api/issues/' + id + '/order', body);
}

export async function cameras(): Promise<CameraDevice[]> {
  return await getJson<CameraDevice[]>('/api/cameras');
}

export async function registerCamera(camera: CameraDevice): Promise<CameraDevice> {
  return await postJson<CameraDevice>('/api/cameras', JSON.stringify(camera as Object));
}

export async function cameraAction(id: string, action: string): Promise<void> {
  const req = http.createHttp();
  try {
    const resp = await req.request(baseUrl + '/api/cameras/' + id + '/' + action, {
      method: http.RequestMethod.POST,
      header: authHeader(true),
      extraData: '{}',
      connectTimeout: 8000,
      readTimeout: 30000
    });
    if (resp.responseCode !== 200) throw new Error('操作失败 HTTP ' + resp.responseCode.toString());
  } finally {
    req.destroy();
  }
}

export async function deleteCamera(id: string): Promise<void> {
  const req = http.createHttp();
  try {
    const resp = await req.request(baseUrl + '/api/cameras/' + id, {
      method: http.RequestMethod.DELETE,
      header: authHeader(false),
      connectTimeout: 8000,
      readTimeout: 15000
    });
    if (resp.responseCode !== 200) throw new Error('删除失败 HTTP ' + resp.responseCode.toString());
  } finally {
    req.destroy();
  }
}

export async function knowledgeStats(): Promise<KnowledgeStats> {
  return await getJson<KnowledgeStats>('/api/knowledge/stats');
}

export async function knowledgeDocuments(): Promise<KnowledgeDocument[]> {
  return await getJson<KnowledgeDocument[]>('/api/knowledge/documents');
}

export async function searchKnowledge(query: string): Promise<KnowledgeHit[]> {
  const body: string = JSON.stringify({ 'query': query, 'topK': 5 } as Record<string, Object>);
  return await postJson<KnowledgeHit[]>('/api/knowledge/search', body);
}

export async function deleteKnowledge(id: string): Promise<void> {
  const req = http.createHttp();
  try {
    const resp = await req.request(baseUrl + '/api/knowledge/documents/' + id, {
      method: http.RequestMethod.DELETE,
      header: authHeader(false),
      connectTimeout: 8000,
      readTimeout: 30000
    });
    if (resp.responseCode !== 200) throw new Error('删除失败 HTTP ' + resp.responseCode.toString());
  } finally {
    req.destroy();
  }
}

export async function reindexKnowledge(): Promise<number> {
  const req = http.createHttp();
  try {
    const resp = await req.request(baseUrl + '/api/knowledge/reindex', {
      method: http.RequestMethod.POST,
      header: authHeader(true),
      extraData: '{}',
      connectTimeout: 10000,
      readTimeout: 120000
    });
    const text: string = resp.result as string;
    if (resp.responseCode !== 200) throw new Error('重建索引 HTTP ' + resp.responseCode.toString());
    const result = JSON.parse(text) as ApiResult<Record<string, number>>;
    return result.code === 0 ? (result.data['chunks'] as number) : 0;
  } finally {
    req.destroy();
  }
}

export async function uploadKnowledge(uri: string, title: string): Promise<KnowledgeDocument> {
  const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const stat = fileIo.statSync(file.fd);
    const size: number = stat.size;
    const buf = new ArrayBuffer(size);
    fileIo.readSync(file.fd, buf);
    const boundary: string = '----LuanKnowledge' + Date.now().toString();
    const enc = new util.TextEncoder();
    const name: string = uri.substring(uri.lastIndexOf('/') + 1);
    const ext: string = name.includes('.') ? name.substring(name.lastIndexOf('.') + 1).toLowerCase() : 'txt';
    const mime: string = ext === 'pdf' ? 'application/pdf' :
      (ext === 'docx' ? 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' : 'text/plain');
    let head: string = '--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="title"\r\n\r\n' + title + '\r\n';
    head += '--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="file"; filename="' + name + '"\r\n' +
      'Content-Type: ' + mime + '\r\n\r\n';
    const tail: string = '\r\n--' + boundary + '--\r\n';
    const headU8 = enc.encodeInto(head);
    const tailU8 = enc.encodeInto(tail);
    const bodyU8 = new Uint8Array(headU8.length + size + tailU8.length);
    bodyU8.set(headU8, 0);
    bodyU8.set(new Uint8Array(buf), headU8.length);
    bodyU8.set(tailU8, headU8.length + size);
    const req = http.createHttp();
    try {
      const resp = await req.request(baseUrl + '/api/knowledge/documents', {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'multipart/form-data; boundary=' + boundary,
          'Authorization': 'Bearer ' + token
        },
        extraData: bodyU8.buffer as ArrayBuffer,
        connectTimeout: 10000,
        readTimeout: 120000
      });
      const text: string = resp.result as string;
      if (resp.responseCode !== 200) throw new Error('上传失败 HTTP ' + resp.responseCode.toString());
      return unwrap<KnowledgeDocument>(text);
    } finally {
      req.destroy();
    }
  } finally {
    fileIo.closeSync(file);
  }
}
