import { ExpandableText } from '../components/ExpandableText';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { Batch, makeId } from '../model/Lab';
import { localTime, parseLocalTime } from '../model/Analysis';
import { averageColor, CameraEvent, ColorDetector, colorDifference, ColorValue, SampleRegion } from '../model/ColorMonitor';
import { CameraFrame, LabCamera, saveCameraPhoto } from '../services/LabCamera';
import { labStore } from '../services/LabStore';

interface CameraRoute {
  batchId: string;
}

@Entry
@Component
struct CameraMonitor {
  @State batch: Batch | null = null;
  @State events: CameraEvent[] = [];
  @State expandedEvents: string[] = [];
  @State currentFrame: image.PixelMap | undefined = undefined;
  @State region: SampleRegion = {
    x: 0.375,
    y: 0.375,
    width: 0.25,
    height: 0.25
  };
  @State threshold: string = '10';
  @State consecutive: string = '3';
  @State previewing: boolean = false;
  @State opening: boolean = false;
  @State permissionDenied: boolean = false;
  @State monitoring: boolean = false;
  @State saving: boolean = false;
  @State message: string = '固定手机和光源，开启摄像头后点击图像选择溶液区域。';
  @State colorText: string = '';
  @State difference: string = '';
  @State selectedId: string = '';
  @State correctedTime: string = '';
  @State note: string = '';
  @StorageLink('labForeground') @Watch('foregroundChanged') foreground: boolean = true;
  private camera: LabCamera = new LabCamera();
  private controller: XComponentController = new XComponentController();
  private surfaceId: string = '';
  private areaWidth: number = 1;
  private areaHeight: number = 1;
  private previousFrame: image.PixelMap | undefined = undefined;
  private latest: CameraFrame | null = null;
  private detector: ColorDetector | null = null;
  private calibration: ColorValue[] = [];
  private candidatePhoto: ArrayBuffer | null = null;
  private baselinePhoto: ArrayBuffer | null = null;
  private pending: CameraEvent | null = null;
  private active: boolean = true;
  private readonly intervalMs: number = 2000;

  aboutToAppear(): void {
    this.load();
  }

  onPageShow(): void {
    this.active = true;
  }

  onPageHide(): void {
    this.active = false;
    this.stop();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.stop();
    this.currentFrame?.release()
      .catch(() => { });
    this.previousFrame?.release()
      .catch(() => { });
    this.currentFrame = undefined;
    this.previousFrame = undefined;
    this.latest = null;
  }

  private foregroundChanged(): void {
    if (!this.foreground) {
      this.stop();
      this.message = '进入后台后已停止监测，回到页面需重新开启并设定基准。';
    }
  }

  private async load(): Promise<void> {
    try {
      await labStore.init(this.getUIContext()
        .getHostContext() as common.UIAbilityContext);
      const params = this.getUIContext()
        .getRouter()
        .getParams() as CameraRoute;
      this.batch = (await labStore.batches()).find((item) => item.id === params.batchId) || null;
      if (!this.batch) {
        throw new Error('实验批次不存在，请返回首页');
      }
      this.events = await labStore.cameraEvents(this.batch.id);
    } catch (error) {
      this.message = (error as Error).message;
    }
  }

  private async start(): Promise<void> {
    if (this.opening || this.saving || !this.batch) {
      return;
    }
    if (!this.surfaceId) {
      this.message = '预览区域尚未就绪，请稍后重试';
      return;
    }
    this.opening = true;
    this.latest = null;
    this.message = '正在开启摄像头…';
    try {
      if (this.permissionDenied) {
        const granted = await abilityAccessCtrl.createAtManager()
          .requestPermissionOnSetting(
            this.getUIContext()
              .getHostContext() as common.UIAbilityContext, ['ohos.permission.CAMERA']);
        if (!this.active || !this.foreground) {
          return;
        }
        if (granted[0] !== 0) {
          throw new Error('未获得摄像头权限，可以继续手动记录');
        }
        this.permissionDenied = false;
      }
      await this.camera.start(this.getUIContext()
        .getHostContext() as common.UIAbilityContext,
        this.surfaceId, this.intervalMs,
        (frame) => this.receive(frame),
        (message) => {
          this.stop();
          if (this.active) {
            this.message = message;
          }
        });
      if (!this.active || !this.foreground) {
        await this.camera.release();
        return;
      }
      this.previewing = true;
      this.message = '每 2 秒采样一次。点击采样图选择区域，再设为基准。';
    } catch (error) {
      if (this.active) {
        this.message = (error as Error).message;
        this.permissionDenied = this.message.includes('未获得摄像头权限');
      }
    } finally {
      this.opening = false;
    }
  }

  private stop(): void {
    this.previewing = false;
    this.monitoring = false;
    this.detector = null;
    this.calibration = [];
    this.camera.release()
      .catch(() => {
        if (this.active) {
          this.message = '摄像头释放异常，请退出页面后重试';
        }
      });
  }

  private calibrate(): void {
    if (!this.previewing || !this.latest || this.saving || this.pending) {
      return;
    }
    try {
      new ColorDetector({
        red: 0,
        green: 0,
        blue: 0
      }, Number(this.threshold), Number(this.consecutive));
      this.calibration = [];
      this.detector = null;
      this.candidatePhoto = null;
      this.baselinePhoto = null;
      this.monitoring = true;
      this.message = '正在采集 3 次基准颜色，请保持画面和溶液稳定。';
    } catch (error) {
      this.message = (error as Error).message;
    }
  }

  private receive(frame: CameraFrame): void {
    if (!this.active || !this.foreground) {
      frame.preview.release()
        .catch(() => { });
      return;
    }
    this.previousFrame?.release()
      .catch(() => { });
    this.previousFrame = this.currentFrame;
    this.currentFrame = frame.preview;
    this.latest = frame;
    try {
      const color = averageColor(frame.pixels, frame.width, frame.height, this.region);
      this.colorText = `RGB ${color.red.toFixed(0)} / ${color.green.toFixed(0)} / ${color.blue.toFixed(0)}`;
      if (!this.monitoring) {
        return;
      }
      const brightness = (color.red + color.green + color.blue) / 3;
      if (brightness < 15 || brightness > 245) {
        this.detector?.resetPending();
        this.candidatePhoto = null;
        if (!this.detector) {
          this.calibration = [];
        }
        this.message = '区域过暗或过亮，已跳过此次采样。请调整光照后重新设置基准。';
        return;
      }
      if (!this.detector) {
        this.calibration.push(color);
        if (this.calibration.length < 3) {
          this.message = `基准采样 ${this.calibration.length} / 3`;
          return;
        }
        const baseline: ColorValue = {
          red: this.calibration.reduce((sum, item) => sum + item.red, 0) / 3,
          green: this.calibration.reduce((sum, item) => sum + item.green, 0) / 3,
          blue: this.calibration.reduce((sum, item) => sum + item.blue, 0) / 3
        };
        this.detector = new ColorDetector(baseline, Number(this.threshold), Number(this.consecutive));
        this.baselinePhoto = frame.jpeg;
        this.message = '正在监测，检测到持续变色后自动停止并保存待核对时间。';
        return;
      }
      const detector = this.detector;
      const value = colorDifference(detector.baseline, color);
      this.difference = `颜色差 ${value.toFixed(1)} / 阈值 ${detector.threshold}`;
      const change = detector.push(color, frame.sampledAt, this.intervalMs);
      if (detector.hits === 1 || (detector.hits > 0 && !this.candidatePhoto)) {
        this.candidatePhoto = frame.jpeg;
      }
      if (!detector.hits) {
        this.candidatePhoto = null;
      }
      if (!change || !this.batch) {
        return;
      }
      this.pending = {
        id: makeId('camera'),
        batchId: this.batch.id,
        sampledAt: change.sampledAt,
        detectedAt: change.detectedAt,
        baseline: change.baseline,
        current: change.current,
        difference: change.difference,
        region: this.region,
        threshold: detector.threshold,
        consecutive: detector.consecutive,
        intervalMs: this.intervalMs,
        photoPath: '',
        baselinePath: '',
        confirmedAt: null,
        note: ''
      };
      this.stop();
      this.persist();
    } catch (error) {
      this.stop();
      this.message = (error as Error).message;
    }
  }

  private async persist(): Promise<void> {
    if (!this.pending || !this.candidatePhoto || !this.baselinePhoto || this.saving) {
      return;
    }
    this.saving = true;
    const event = this.pending;
    try {
      const context = this.getUIContext()
        .getHostContext() as common.UIAbilityContext;
      event.photoPath = await saveCameraPhoto(context, event.id, this.candidatePhoto);
      event.baselinePath = await saveCameraPhoto(context, `${event.id}_baseline`, this.baselinePhoto);
      await labStore.saveCameraEvent(event);
      this.pending = null;
      this.candidatePhoto = null;
      this.baselinePhoto = null;
      if (this.active) {
        this.events = [event, ...this.events.filter((item) => item.id !== event.id)];
        this.message = '变色时间和图片已保存，请核对。继续观察需重新设定基准。';
      }
    } catch (error) {
      if (this.active) {
        this.message = `保存失败：${(error as Error).message}。请重试保存，离开前勿丢弃待保存结果。`;
      }
    } finally {
      this.saving = false;
    }
  }

  private selectRegion(x: number, y: number): void {
    if (this.monitoring || !this.currentFrame) {
      return;
    }
    this.region = {
      x: Math.min(1 - this.region.width, Math.max(0, x / this.areaWidth - this.region.width / 2)),
      y: Math.min(1 - this.region.height, Math.max(0, y / this.areaHeight - this.region.height / 2)),
      width: this.region.width,
      height: this.region.height
    };
    this.difference = '';
  }

  private async confirm(event: CameraEvent): Promise<void> {
    const time = parseLocalTime(this.correctedTime);
    if (time === null || time > Date.now() || time < (this.batch?.startedAt || 0)) {
      this.message = '请输入批次开始后、当前时间之前的有效时间';
      return;
    }
    this.saving = true;
    try {
      await labStore.confirmCameraEvent(event.id, event.batchId, time, this.note);
      this.events = await labStore.cameraEvents(event.batchId);
      this.selectedId = '';
      this.message = '核对结果已保存，原始检测时间保留。';
    } catch (error) {
      this.message = (error as Error).message;
    } finally {
      this.saving = false;
    }
  }

  onBackPress(): boolean {
    if (this.saving || this.pending) {
      this.message = '请等待保存完成；若保存失败，请先重试保存。';
      return true;
    }
    this.stop();
    return false;
  }

  build() {
    Column({
      space: 16
    }) {
      Row({
        space: 16
      }) {
        Button('返回')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .backgroundColor('#ECEEF1')
          .fontColor('#2F63A6')
          .onClick(() => {
            if (!this.onBackPress()) {
              this.getUIContext()
                .getRouter()
                .back();
            }
          })
        Text('变色监测')
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor('#25282D')
      }.width('100%')
      Scroll() {
        Column({
          space: 16
        }) {
          Text(this.batch?.name || '正在读取批次…')
            .fontSize(16)
            .width('100%')
          Stack({
            alignContent: Alignment.TopStart
          }) {
            XComponent({
              id: 'lab-camera-preview',
              type: XComponentType.SURFACE,
              controller: this.controller
            })
              .width('100%')
              .height('100%')
              .onLoad(() => {
                this.surfaceId = this.controller.getXComponentSurfaceId();
              })
            if (this.currentFrame) {
              Image(this.currentFrame)
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Fill)
                .hitTestBehavior(HitTestMode.None)
              Rect()
                .width(`${this.region.width * 100}%`)
                .height(`${this.region.height * 100}%`)
                .position({
                  x: `${this.region.x * 100}%`,
                  y: `${this.region.y * 100}%`
                })
                .fill(Color.Transparent)
                .stroke(Color.White)
                .strokeWidth(2)
                .hitTestBehavior(HitTestMode.None)
            }
          }.width('100%')
            .aspectRatio(4 / 3)
            .backgroundColor('#25282D')
            .onAreaChange((oldArea, area) => {
              this.areaWidth = Number(area.width);
              this.areaHeight = Number(area.height);
            })
            .onTouch((event) => {
              if (event.type === TouchType.Down && event.touches.length) {
                this.selectRegion(event.touches[0].x, event.touches[0].y);
              }
            })
          Text(this.message)
            .fontSize(14)
            .fontColor('#555D68')
            .width('100%')
          Text(`${this.colorText}${this.difference ? `\n${this.difference}` : ''}`)
            .fontSize(14)
            .fontColor('#2F63A6')
            .width('100%')
          Row({
            space: 12
          }) {
            Button(this.opening ? '开启中…' : this.previewing ? '停止摄像头' : this.permissionDenied ? '允许相机权限' : '开启摄像头')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .layoutWeight(1)
              .backgroundColor('#ECEEF1')
              .fontColor('#2F63A6')
              .enabled(!this.opening && !this.saving && !this.pending && this.batch !== null)
              .onClick(() => {
                if (this.previewing) {
                  this.stop();
                  this.message = '摄像头已停止。';
                } else {
                  this.start();
                }
              })
            Button(this.monitoring ? '正在监测' : '设为基准并监测')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .layoutWeight(1)
              .backgroundColor('#2F63A6')
              .enabled(this.previewing && this.latest !== null && !this.monitoring && !this.saving)
              .onClick(() => this.calibrate())
          }.width('100%')
          if (this.pending && !this.saving) {
            Button('重试保存检测结果')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .backgroundColor('#2F63A6')
              .onClick(() => this.persist())
          }
          Text('监测参数')
            .fontSize(18)
            .fontWeight(FontWeight.Medium)
            .width('100%')
          Text('颜色差阈值（0～100，默认 10）')
            .fontSize(14)
            .width('100%')
          TextInput({
            text: this.threshold,
            placeholder: '输入阈值'
          })
            .borderRadius(8)
            .backgroundColor('#F2F3F5')
            .enabled(!this.monitoring && !this.saving)
            .onChange((text) => this.threshold = text)
          Text('连续超过阈值的次数（2～10）')
            .fontSize(14)
            .width('100%')
          TextInput({
            text: this.consecutive,
            placeholder: '输入连续次数'
          })
            .borderRadius(8)
            .backgroundColor('#F2F3F5')
            .enabled(!this.monitoring && !this.saving)
            .onChange((text) => this.consecutive = text)
          Text('观察框大小')
            .fontSize(14)
            .width('100%')
          Slider({
            value: this.region.width * 100,
            min: 10,
            max: 60,
            step: 5
          })
            .width('100%')
            .enabled(!this.monitoring && !this.saving)
            .onChange((value) => {
              const size = value / 100;
              this.region = {
                x: Math.min(this.region.x, 1 - size),
                y: Math.min(this.region.y, 1 - size),
                width: size,
                height: size
              };
            })
          ExpandableText({
            text: '比较观察区平均 RGB，默认阈值需按实验试调。保持光照和位置不变，避开瓶壁、反光与气泡。采样间隔约 2 秒，记录首次持续超阈值的采样请求时间，不等同于变色的精确瞬间。进入后台会停止监测。',
            textSize: 13,
            color: '#717780'
          })
            .width('100%')
          Divider()
            .color('#E2E5E9')
          Text(`变色时间记录 · ${this.events.length} 条`)
            .fontSize(18)
            .fontWeight(FontWeight.Medium)
            .width('100%')
          ForEach(this.events, (event: CameraEvent) => {
            Column({
              space: 12
            }) {
              Row({
                space: 8
              }) {
                Text(`${event.confirmedAt === null ? '待核对' : '已核对'} · ${localTime(event.confirmedAt || event.sampledAt)}`)
                  .fontSize(14)
                  .maxLines(1)
                  .textOverflow({
                    overflow: TextOverflow.Ellipsis
                  })
                  .layoutWeight(1)
                Button(this.expandedEvents.includes(event.id) ? '收起' : '展开')
                  .type(ButtonType.Normal)
                  .fontSize(13)
                  .height(36)
                  .backgroundColor(Color.Transparent)
                  .fontColor('#2F63A6')
                  .enabled(!this.saving)
                  .onClick(() => this.expandedEvents = this.expandedEvents.includes(event.id)
                    ? this.expandedEvents.filter((id) => id !== event.id) : [...this.expandedEvents, event.id])
              }.width('100%')
              if (this.expandedEvents.includes(event.id)) {
                Text(`首次超阈值 ${localTime(event.sampledAt)}\n持续变化确认 ${localTime(event.detectedAt)}\n颜色差 ${event.difference.toFixed(1)}，阈值 ${event.threshold}，连续 ${event.consecutive} 次`)
                  .fontSize(13)
                  .fontColor('#717780')
                  .width('100%')
                Row({
                  space: 8
                }) {
                  Image(`file://${event.baselinePath}`)
                    .layoutWeight(1)
                    .height(110)
                    .objectFit(ImageFit.Contain)
                    .accessibilityText('基准图像')
                  Image(`file://${event.photoPath}`)
                    .layoutWeight(1)
                    .height(110)
                    .objectFit(ImageFit.Contain)
                    .accessibilityText('首次超阈值图像')
                }.width('100%')
                Text('左：基准采样　右：首次超阈值采样')
                  .fontSize(13)
                  .fontColor('#717780')
                  .width('100%')
                if (event.note) {
                  Text(event.note)
                    .fontSize(14)
                    .width('100%')
                }
                Button('核对 / 校正')
                  .type(ButtonType.Normal)
                  .borderRadius(8)
                  .backgroundColor('#ECEEF1')
                  .fontColor('#2F63A6')
                  .enabled(!this.monitoring && !this.saving)
                  .onClick(() => {
                    this.selectedId = event.id;
                    this.correctedTime = localTime(event.confirmedAt || event.sampledAt);
                    this.note = event.note;
                  })
                if (this.selectedId === event.id) {
                  TextInput({
                    text: this.correctedTime,
                    placeholder: 'YYYY-MM-DD HH:mm:ss'
                  })
                    .enabled(!this.saving)
                    .onChange((text) => this.correctedTime = text)
                  TextInput({
                    text: this.note,
                    placeholder: '核对备注，例如光照变化或人工观察结果'
                  })
                    .enabled(!this.saving)
                    .onChange((text) => this.note = text)
                  Button('确认核对结果')
                    .type(ButtonType.Normal)
                    .borderRadius(8)
                    .backgroundColor('#2F63A6')
                    .enabled(!this.saving)
                    .onClick(() => this.confirm(event))
                }
              }
              Divider()
                .color('#E2E5E9')
            }.width('100%')
          }, (event: CameraEvent) => `${event.id}_${event.confirmedAt}_${event.note}`)
        }.width('100%')
          .padding({
            bottom: 24
          })
      }.layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
    }.padding(20)
      .width('100%')
      .height('100%')
      .backgroundColor(Color.White)
  }
}
