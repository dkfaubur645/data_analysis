import { common } from '@kit.AbilityKit';
import { Batch, FieldValue, Formula, LabField, LabRecord, makeId } from '../model/Lab';
import { calculate, displayNumber, localTime, parseLocalTime, validateRecord, valueOf } from '../model/Analysis';
import { labStore } from '../services/LabStore';
import { LabAI } from '../services/LabAI';
import { LabSpeech } from '../services/LabSpeech';

interface RecordRoute {
  batchId: string;
  recordId?: string;
}

@Entry
@Component
struct RecordEditor {
  @State batch: Batch | null = null;
  @State values: FieldValue[] = [];
  @State sampledTime: string = '';
  @State input: string = '';
  @State source: string = '手动';
  private inputSource: string = '文字AI';
  @State warnings: string[] = [];
  @State message: string = '';
  @State busy: boolean = true;
  @State recording: boolean = false;
  @State speechPending: boolean = false;
  @State acknowledged: boolean = false;
  @StorageLink('labForeground') @Watch('foregroundChanged') foreground: boolean = true;
  private speech: LabSpeech = new LabSpeech();
  private ai: LabAI | null = null;
  private original: string = '';
  private recordId: string = makeId('r');
  private editing: boolean = false;
  private savedAt: number = 0;
  private active: boolean = true;
  private leaving: boolean = false;

  private foregroundChanged(): void {
    if (!this.foreground) {
      this.ai?.cancel();
      this.speech.release()
        .catch(() => { });
    }
  }

  aboutToAppear(): void {
    this.load();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.ai?.cancel();
    this.speech.release()
      .catch(() => { });
  }

  onPageHide(): void {
    this.speech.release()
      .catch(() => { });
  }

  private async load(): Promise<void> {
    try {
      await labStore.init(this.getUIContext()
        .getHostContext() as common.UIAbilityContext);
      const params = this.getUIContext()
        .getRouter()
        .getParams() as RecordRoute;
      const batch = (await labStore.batches()).find((item) => item.id === params.batchId);
      if (!batch)
        throw new Error('实验批次不存在，请返回首页');
      this.batch = batch;
      this.values = batch.schema.fields.map((field): FieldValue => ({
        fieldId: field.id,
        value: ''
      }));
      this.sampledTime = localTime(Date.now());
      if (params.recordId) {
        const record = (await labStore.records(batch.id)).find((item) => item.id === params.recordId);
        if (!record)
          throw new Error('记录不存在');
        this.editing = true;
        this.recordId = record.id;
        this.savedAt = record.savedAt;
        this.values = record.values;
        this.sampledTime = localTime(record.sampledAt);
        this.source = record.source;
        this.original = record.original;
        this.input = record.original;
      }
    } catch (error) {
      this.message = (error as Error).message;
      this.batch = null;
    }
    finally {
      this.busy = false;
    }
  }

  private setValue(id: string, text: string): void {
    this.values = this.values.map((item) => item.fieldId === id ? {
      fieldId: id,
      value: text
    } : item);
    this.acknowledged = false;
  }

  private async parse(): Promise<void> {
    if (this.busy || this.speechPending || !this.batch)
      return;
    if (this.values.some((item) => item.value.trim())) {
      this.getUIContext()
        .showAlertDialog({
          title: '替换当前表单？',
          message: 'AI整理成功后将替换表单字段，未提取到的字段会留空。',
          primaryButton: {
            value: '取消',
            action: () => { }
          },
          secondaryButton: {
            value: '整理并替换',
            action: () => {
              this.performParse();
            }
          }
        });
    } else
      await this.performParse();
  }

  private async performParse(): Promise<void> {
    if (this.busy || !this.batch)
      return;
    this.busy = true;
    this.message = '';
    this.acknowledged = false;
    const text = this.input;
    try {
      this.ai = new LabAI(await labStore.apiConfig(), labStore.sessionKey);
      const draft = await this.ai.parseRecord(text, this.batch.schema);
      if (!this.active)
        return;
      this.values = this.batch.schema.fields.map((field): FieldValue => ({
        fieldId: field.id,
        value: valueOf(draft.values, field.id)
      }));
      if (draft.sampledAt !== null)
        this.sampledTime = localTime(draft.sampledAt);
      this.warnings = draft.warnings;
      this.original = text;
      this.source = this.inputSource;
      this.message = '整理完成，请核对所有字段和采样时间，再确认保存。';
    } catch (error) {
      if (this.active)
        this.message = (error as Error).message;
    }
    finally {
      if (this.active)
        this.busy = false;
    }
  }

  private async recordVoice(): Promise<void> {
    if (this.busy)
      return;
    if (this.recording) {
      this.recording = false;
      try {
        await this.speech.stop();
      } catch (error) {
        this.message = '录音停止失败，已识别文字保留';
        await this.speech.release();
      }
      return;
    }
    if (this.speechPending)
      return;
    this.speechPending = true;
    this.recording = true;
    this.message = '正在录音，点击停止；最长60秒。';
    const prefix = this.input.trim();
    try {
      const text = await this.speech.transcribe(this.getUIContext()
        .getHostContext() as common.UIAbilityContext,
        (partial) => {
          if (this.active)
            this.input = `${prefix}${prefix ? '\n' : ''}${partial}`;
        });
      if (!this.active)
        return;
      this.input = `${prefix}${prefix ? '\n' : ''}${text}`;
      this.inputSource = '语音AI';
      this.message = text ? '识别完成，可修改文字后点击AI整理。' : '未识别到内容，可以重新录音或手动输入。';
    } catch (error) {
      if (this.active)
        this.message = (error as Error).message;
    }
    finally {
      if (this.active) {
        this.recording = false;
        this.speechPending = false;
      }
    }
  }

  private async save(): Promise<void> {
    if (this.busy || this.speechPending || !this.batch)
      return;
    const time = parseLocalTime(this.sampledTime);
    if (time === null) {
      this.message = '采样时间请按 YYYY-MM-DD HH:mm:ss 填写，并确认日期有效';
      return;
    }
    const record: LabRecord = {
      id: this.recordId,
      batchId: this.batch.id,
      sampledAt: time,
      savedAt: this.editing ? this.savedAt : Date.now(),
      values: this.values,
      source: this.source,
      original: this.original
    };
    const error = validateRecord(record, this.batch.schema);
    if (error) {
      this.message = error;
      return;
    }
    if (!this.acknowledged) {
      this.message = '请先勾选已核对字段、采样时间和提示';
      return;
    }
    this.busy = true;
    try {
      await labStore.saveRecord(record, this.batch, this.editing);
      this.leaving = true;
      this.getUIContext()
        .getRouter()
        .back();
    }
    catch (error) {
      this.message = (error as Error).message;
    }
    finally {
      this.busy = false;
    }
  }

  onBackPress(): boolean {
    if (this.leaving)
      return false;
    this.getUIContext()
      .showAlertDialog({
        title: '离开数据录入？',
        message: '未保存的输入将丢失。',
        primaryButton: {
          value: '继续录入',
          action: () => { }
        },
        secondaryButton: {
          value: '离开',
          action: () => {
            this.leaving = true;
            this.getUIContext()
              .getRouter()
              .back();
          }
        }
      });
    return true;
  }

  build() {
    Column({
      space: 12
    }) {
      Row() {
        Button('返回')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .fontSize(15)
          .backgroundColor('#ECEEF1')
          .fontColor('#353A42')
          .onClick(() => this.onBackPress())
        Text(this.editing ? '修改记录' : '记录实验数据')
          .fontSize(21)
          .fontWeight(FontWeight.Medium)
          .margin({
            left: 12
          })
          .layoutWeight(1)
      }.width('100%')
      Scroll() {
        Column({
          space: 16
        }) {
          if (this.batch) {
            Text(this.batch.name)
              .fontSize(14)
              .fontColor('#2F63A6')
              .width('100%')
            if (this.batch.demo)
              Text('演示批次 · 非真实实验')
                .fontSize(13)
                .fontColor('#B45309')
                .width('100%')
          }
          if (this.message)
            Text(this.message)
              .fontSize(14)
              .fontColor('#B45309')
              .width('100%')
          Column({
            space: 12
          }) {
            Text('快速录入')
              .fontSize(18)
              .fontWeight(FontWeight.Medium)
              .width('100%')
            Text('输入文字或录音，整理后在下方核对。')
              .fontSize(13)
              .fontColor('#717780')
              .width('100%')
            TextArea({
              text: this.input,
              placeholder: '输入或说出采样时间、指标和数值…'
            })
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .fontSize(16)
              .height(130)
              .enabled(!this.busy && !this.speechPending)
              .onChange((text) => this.input = text)
            Row({
              space: 10
            }) {
              Button(this.recording ? '停止录音' : this.speechPending ? '识别中…' : '语音输入')
                .type(ButtonType.Normal)
                .borderRadius(8)
                .height(42)
                .fontSize(15)
                .layoutWeight(1)
                .backgroundColor(this.recording ? '#DC2626' : '#ECEEF1')
                .fontColor(this.recording ? Color.White : '#2F63A6')
                .enabled(!this.busy && (this.recording || !this.speechPending))
                .onClick(() => this.recordVoice())
              Button(this.busy ? '处理中…' : '整理数据')
                .type(ButtonType.Normal)
                .borderRadius(8)
                .height(42)
                .fontSize(15)
                .layoutWeight(1)
                .backgroundColor('#2F63A6')
                .enabled(!this.busy && !this.speechPending && this.batch !== null)
                .onClick(() => this.parse())
            }.width('100%')
          }.padding(16)
            .backgroundColor(Color.White)
            .borderRadius(8)
            .width('100%')
          Column({
            space: 12
          }) {
            Text('实验数据')
              .fontSize(18)
              .fontWeight(FontWeight.Medium)
              .width('100%')
            Text('采样时间（本地时间）')
              .fontSize(13)
              .fontColor('#717780')
              .width('100%')
            TextInput({
              text: this.sampledTime,
              placeholder: 'YYYY-MM-DD HH:mm:ss'
            })
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .fontSize(16)
              .enabled(!this.busy)
              .onChange((text) => {
                this.sampledTime = text;
                this.acknowledged = false;
              })
            if (this.batch) {
              ForEach(this.batch.schema.fields, (field: LabField) => {
                Column({
                  space: 6
                }) {
                  Text(`${field.name}${field.unit ? `（${field.unit}）` : ''}${field.required ? ' *' : ''}`)
                    .fontSize(14)
                    .width('100%')
                  TextInput({
                    text: valueOf(this.values, field.id),
                    placeholder: field.kind === 'number' ? '输入数值' : field.kind === 'category' ? '输入类别' : '填写文字'
                  })
                    .borderRadius(8)
                    .backgroundColor('#F2F3F5')
                    .fontSize(16)
                    .enabled(!this.busy)
                    .onChange((text) => this.setValue(field.id, text))
                }.width('100%')
              }, (field: LabField) => field.id)
              ForEach(this.batch.schema.formulas, (formula: Formula) => {
                Text(`${formula.name}：${calculate(formula.expression, this.values, this.batch!.schema).error || displayNumber(calculate(formula.expression, this.values, this.batch!.schema)
                  .value)} ${formula.unit}`)
                  .fontSize(13)
                  .fontColor('#2F63A6')
                  .width('100%')
              }, (formula: Formula) => formula.id)
            }
            ForEach(this.warnings, (warning: string, index: number) => {
              Text(`待核对：${warning}`)
                .fontSize(13)
                .fontColor('#B45309')
                .width('100%')
            }, (warning: string, index: number) => `${index}_${warning}`)
            Row({
              space: 6
            }) {
              Checkbox()
                .select(this.acknowledged)
                .enabled(!this.busy)
                .onChange((value) => this.acknowledged = value)
              Text('已核对字段、采样时间和提示')
                .fontSize(13)
                .layoutWeight(1)
            }.width('100%')
            Button(this.busy ? '处理中…' : '确认保存')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .width('100%')
              .backgroundColor('#2F63A6')
              .enabled(!this.busy && !this.speechPending && this.batch !== null)
              .onClick(() => this.save())
          }.padding(16)
            .backgroundColor(Color.White)
            .borderRadius(8)
            .width('100%')
        }.width('100%')
          .padding({
            bottom: 24
          })
      }.layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
    }.width('100%')
      .height('100%')
      .padding(20)
      .backgroundColor('#F5F6F8')
  }
}
