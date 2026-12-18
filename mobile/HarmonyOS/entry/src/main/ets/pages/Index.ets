/*
 * pages/Index.ets —— MoDown 鸿蒙壳的唯一页面：一个铺满全屏的 ArkWeb。
 *
 * 加载的是 rawfile 里的 vite mobile 产物（构建脚本 mobile/build-hap.ps1 负责拷进去），
 * 通过 javaScriptProxy 把 XmdBridge 挂成 window.nativeHarmony：
 *   invoke      同步方法（文件读写、文件树）
 *   invokeAsync 异步方法（在 asyncMethodList 里声明，H5 直接拿到 Promise）
 * 另有一个 2px 的隐藏 Web 专门用来排版「导出 PDF」的 HTML，然后交给系统打印界面。
 *
 * 为什么不直接 Web({ src: $rawfile('index.html') })：
 * resource:// 协议下页面 origin 是 null，部分 ArkWeb 版本会按 CORS 拦截
 * <script type="module"> / 动态 import / Worker，表现就是应用在前台但整页空白。
 * 这里改用一个不会真正联网的虚拟 https 源，由 onInterceptRequest 从 rawfile 回源，
 * 所有 ES Module、localStorage 与 worker 都有正常的同源环境（远程图片仍走网络）。
 */
import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { resourceManager } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { XmdBridge } from '../bridge/XmdBridge';

const DOMAIN: number = 0x3451;
const TAG: string = 'MoDown';

/** 虚拟本地源：只用于给 rawfile 一个正常的同源 origin，请求全部由 onInterceptRequest 拦截 */
const LOCAL_ORIGIN: string = 'https://modown.local';
const LOCAL_INDEX: string = LOCAL_ORIGIN + '/index.html';

const MIME_EXT: string[] = [
  '.html', '.htm', '.js', '.mjs', '.css', '.json', '.svg', '.png', '.jpg', '.jpeg',
  '.gif', '.webp', '.ico', '.bmp', '.ttf', '.otf', '.woff', '.woff2', '.wasm', '.map',
  '.txt', '.md', '.xml', '.csv', '.pdf', '.mp3', '.wav', '.mp4', '.webm'
];
const MIME_TYPE: string[] = [
  'text/html', 'text/html', 'text/javascript', 'text/javascript', 'text/css',
  'application/json', 'image/svg+xml', 'image/png', 'image/jpeg', 'image/jpeg',
  'image/gif', 'image/webp', 'image/x-icon', 'image/bmp', 'font/ttf', 'font/otf',
  'font/woff', 'font/woff2', 'application/wasm', 'application/json', 'text/plain',
  'text/markdown', 'application/xml', 'text/csv', 'application/pdf', 'audio/mpeg',
  'audio/wav', 'video/mp4', 'video/webm'
];

function mimeOf(path: string): string {
  const lower: string = path.toLowerCase();
  for (let i = 0; i < MIME_EXT.length; i++) {
    if (lower.endsWith(MIME_EXT[i])) {
      return MIME_TYPE[i];
    }
  }
  return 'application/octet-stream';
}

@Entry
@Component
struct Index {
  private ctrl: webview.WebviewController = new webview.WebviewController();
  private printCtrl: webview.WebviewController = new webview.WebviewController();
  private bridge: XmdBridge = new XmdBridge();
  private resMgr: resourceManager.ResourceManager | null = null;
  @State private printing: boolean = false;
  @State private printSrc: string = '';

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host) {
      const ctx = host as common.UIAbilityContext;
      this.resMgr = ctx.resourceManager;
      this.bridge.attach(ctx, this.ctrl, this.printCtrl);
    } else {
      hilog.error(DOMAIN, TAG, '拿不到 UIAbilityContext，原生桥未挂载');
    }
    this.bridge.setPrintHooks(
      (url: string): void => {
        this.printSrc = url;
        this.printing = true;
      },
      (): void => {
        this.printing = false;
      }
    );
  }

  /** 系统返回键/侧滑：H5 有浮层时先关浮层，没有才让系统退出应用 */
  onBackPress(): boolean {
    return this.bridge.handleBack();
  }

  /** 把虚拟本地源的请求映射回 rawfile；不属于该源的请求返回 null 交给网络/系统处理 */
  private interceptLocal(url: string): WebResourceResponse | null {
    if (url !== LOCAL_ORIGIN && !url.startsWith(LOCAL_ORIGIN + '/')) {
      return null;
    }
    let path: string = url.substring(LOCAL_ORIGIN.length);
    const q: number = path.indexOf('?');
    if (q >= 0) path = path.substring(0, q);
    const h: number = path.indexOf('#');
    if (h >= 0) path = path.substring(0, h);
    if (path.length === 0 || path === '/') {
      path = '/index.html';
    }
    let rel: string = path.startsWith('/') ? path.substring(1) : path;
    try {
      rel = decodeURIComponent(rel);
    } catch (e) {
      /* 非法转义按原样查找，最终由 rawfile 找不到返回 404 */
    }
    const segments: string[] = rel.split('/');
    for (let i = 0; i < segments.length; i++) {
      if (segments[i] === '..') {
        return this.notFound();
      }
    }

    const response: WebResourceResponse = new WebResourceResponse();
    response.setResponseEncoding('utf-8');
    response.setResponseMimeType(mimeOf(rel));
    response.setResponseCode(200);
    response.setReasonMessage('OK');
    try {
      if (!this.resMgr) {
        throw new Error('resourceManager 尚未初始化');
      }
      const bytes: Uint8Array = this.resMgr.getRawFileContentSync(rel);
      const copy: Uint8Array = new Uint8Array(bytes.length);
      copy.set(bytes);
      response.setResponseData(copy.buffer as ArrayBuffer);
      response.setResponseIsReady(true);
      return response;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'rawfile 读取失败：%{public}s', rel);
      return this.notFound();
    }
  }

  private notFound(): WebResourceResponse {
    const response: WebResourceResponse = new WebResourceResponse();
    response.setResponseEncoding('utf-8');
    response.setResponseMimeType('text/plain');
    response.setResponseCode(404);
    response.setReasonMessage('Not Found');
    response.setResponseData('');
    response.setResponseIsReady(true);
    return response;
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Web({ src: LOCAL_INDEX, controller: this.ctrl })
        .onInterceptRequest((event) => {
          return this.interceptLocal(event.request.getRequestUrl());
        })
        .onConsole((event) => {
          if (event.message.getMessageLevel() === MessageLevel.Error) {
            hilog.error(DOMAIN, TAG, 'H5 console error: %{public}s (%{public}s:%{public}d)',
              event.message.getMessage(), event.message.getSourceId(), event.message.getLineNumber());
          }
          return false;
        })
        .onErrorReceive((event) => {
          hilog.error(DOMAIN, TAG, 'Web 资源加载失败: %{public}s code=%{public}d %{public}s',
            event.request.getRequestUrl(), event.error.getErrorCode(), event.error.getErrorInfo());
        })
        .id('xmdMain')
        .width('100%')
        .height('100%')
        .backgroundColor('#F7F4F0')
        // H5 依赖：JS 桥、localStorage（设置项）、file:// 子资源、远程图片
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .databaseAccess(true)
        .fileAccess(true)
        .mixedMode(MixedMode.All)
        .zoomAccess(false)
        .verticalScrollBarAccess(false)
        .horizontalScrollBarAccess(false)
        .overScrollMode(OverScrollMode.NEVER)
        .textZoomRatio(100)
        .imageAccess(true)
        // 明确使用系统默认软键盘，避免部分设备/版本被当成自定义键盘路径而不弹出
        .onInterceptKeyboardAttach(() => {
          const options: WebKeyboardOptions = { useSystemKeyboard: true };
          return options;
        })
        .javaScriptProxy({
          object: this.bridge,
          name: 'nativeHarmony',
          methodList: ['invoke'],
          asyncMethodList: ['invokeAsync'],
          controller: this.ctrl
        })
        .onPageEnd(() => {
          hilog.info(DOMAIN, TAG, 'H5 加载完成');
        })

      // 导出 PDF：把渲染好的 HTML 塞进这个几乎不可见的 Web，排版完成后交给系统打印框架
      if (this.printing) {
        Web({ src: this.printSrc, controller: this.printCtrl })
          .id('xmdPrint')
          .width(2)
          .height(2)
          .opacity(0.02)
          .javaScriptAccess(false)
          .fileAccess(true)
          .onPageEnd(() => {
            this.bridge.onPrintPageEnd();
          })
          .onErrorReceive(() => {
            this.bridge.onPrintError();
          })
      }
    }
    .width('100%')
    .height('100%')
  }
}
