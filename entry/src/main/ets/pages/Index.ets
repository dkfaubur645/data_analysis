import { buildChatContext, ChatDataContext } from '../model/ChatContext';
import { ExpandableText } from '../components/ExpandableText';
import { removeCameraPhotos } from '../services/LabCamera';
import { common } from '@kit.AbilityKit';
import { ApiConfig, Batch, ChartPoint, emptyTemplate, Formula, LabField, LabRecord, Template } from '../model/Lab';
import { categories, displayNumber, filterRecords, localTime, metric, statistics, valueOf } from '../model/Analysis';
import { LabChart } from '../components/LabChart';
import { labStore } from '../services/LabStore';
import { AIChatMessage, LabAI, plainChatText } from '../services/LabAI';
import { isStepPlan, normalizeApiConfig, STEP_PLAN_MODEL } from '../services/ApiEndpoint';

interface MetricOption {
  id: string;
  name: string;
  unit: string;
}

interface ChatMessage {
  status: string;
  error: string;
  context: ChatDataContext;
  id: string;
  role: string;
  content: string;
}

@Entry
@Component
struct Index {
  @State tab: number = 0;
  @State template: Template = emptyTemplate();
  @State batches: Batch[] = [];
  @State @Watch('chatBatchChanged') batchId: string = '';
  @State @Watch('chatVisibilityChanged') chatVisible: boolean = false;
  @State chatPending: boolean = false;
  private chatAI: LabAI | null = null;
  private chatGeneration: number = 0;
  @State chatInput: string = '';
  @State chatMessages: ChatMessage[] = [];
  @State chatContext: ChatDataContext | null = null;
  private chatScroller: Scroller = new Scroller();
  private chatSequence: number = 0;
  @State records: LabRecord[] = [];
  @State expandedRecords: string[] = [];
  @State batchName: string = '';
  @State batchNote: string = '';
  @State message: string = '';
  @State loading: boolean = true;
  @State ready: boolean = false;
  @State busy: boolean = false;
  @State range: string = '20';
  @State metricId: string = '';
  @State chartType: string = 'line';
  @State endpoint: string = '';
  @State model: string = '';
  @State protocol: string = 'structured';
  @State apiKey: string = '';
  @State editingApi: boolean = false;
  @StorageLink('labForeground') @Watch('foregroundChanged') foreground: boolean = true;
  private ai: LabAI | null = null;
  private visible: boolean = true;

  private chatBatchChanged(): void {
    this.cancelChat();
    this.chatVisible = false;
    this.chatInput = '';
    this.chatMessages = [];
    this.chatContext = null;
  }

  private prepareChatContext(): ChatDataContext | null {
    const batch = this.batch();
    this.chatContext = batch ? buildChatContext(batch, this.records, {
      range: this.range,
      metricId: this.metricId,
      chartType: this.chartType
    }) : null;
    return this.chatContext;
  }

  private openChat(): void {
    if (this.loading || !this.batch())
      return;
    this.prepareChatContext();
    this.chatVisible = true;
  }

  private chatScope(): string {
    const context = this.chatContext;
    if (!context)
      return '尚未准备数据';
    const scope = `${this.rangeName(context.filter.range)} · ${this.metricName(context.filter.metricId, context.filter.chartType)} · ${context.filteredCount} 条记录`;
    return context.omittedCount ? `${scope}；统计使用全部记录，明细取最近 ${context.includedCount} 条`
      : `${scope}；明细与统计均已准备`;
  }

  private chatVisibilityChanged(): void {
    if (!this.chatVisible)
      this.cancelChat();
  }

  private cancelChat(): void {
    ++this.chatGeneration;
    this.chatAI?.cancel();
    this.chatAI = null;
    if (this.chatPending) {
      this.chatMessages = this.chatMessages.map((item): ChatMessage => ({
        id: item.id,
        role: item.role,
        content: item.content,
        context: item.context,
        status: item.status === 'pending' ? 'failed' : item.status,
        error: item.status === 'pending' ? '请求已取消，可以重试。' : item.error
      }));
    }
    this.chatPending = false;
  }

  private setChatStatus(id: string, status: string, error: string = ''): void {
    this.chatMessages = this.chatMessages.map((item): ChatMessage => ({
      id: item.id,
      role: item.role,
      content: item.content,
      context: item.context,
      status: item.id === id ? status : item.status,
      error: item.id === id ? error : item.error
    }));
  }

  private sendChatQuestion(): void {
    const question = this.chatInput.trim();
    if (!question || this.chatPending || !this.batch() || this.loading)
      return;
    const context = this.prepareChatContext();
    if (!context)
      return;
    const last = this.chatMessages[this.chatMessages.length - 1];
    if (last && last.status === 'failed' && last.content === question &&
      JSON.stringify(last.context.filter) === JSON.stringify(context.filter) &&
      JSON.stringify(last.context.records) === JSON.stringify(context.records) &&
      JSON.stringify(last.context.statistics) === JSON.stringify(context.statistics) &&
      JSON.stringify(last.context.categories) === JSON.stringify(context.categories)) {
      this.requestChatAnswer(last);
      return;
    }
    this.chatSequence++;
    const item: ChatMessage = {
      id: `chat_${this.chatSequence}`,
      role: 'user',
      content: question,
      context: context,
      status: 'pending',
      error: ''
    };
    this.chatMessages = [...this.chatMessages, item];
    this.requestChatAnswer(item);
  }

  private async requestChatAnswer(question: ChatMessage): Promise<void> {
    if (this.chatPending || !this.chatVisible || this.loading || !this.foreground ||
      question.context.batchId !== this.batchId)
      return;
    const generation = ++this.chatGeneration;
    this.chatPending = true;
    this.chatContext = question.context;
    this.setChatStatus(question.id, 'pending');
    const history: AIChatMessage[] = this.chatMessages
      .filter((item) => item.id !== question.id && item.status === 'sent')
      .map((item): AIChatMessage => ({
        role: item.role,
        content: item.role === 'user'
          ? `${item.content}\n[当时数据范围：${item.context.filter.range}，共${item.context.filteredCount}条，快照时间${item.context.generatedAt}]`
          : item.content
      }));
    try {
      const config = await labStore.apiConfig();
      if (generation !== this.chatGeneration)
        return;
      this.chatAI = new LabAI(config, labStore.sessionKey);
      const answer = await this.chatAI.askData(question.content, question.context, history);
      if (generation !== this.chatGeneration)
        return;
      this.setChatStatus(question.id, 'sent');
      this.chatSequence++;
      this.chatMessages = [...this.chatMessages, {
        id: `chat_${this.chatSequence}`,
        role: 'assistant',
        content: answer,
        context: question.context,
        status: 'sent',
        error: ''
      }];
      if (this.chatInput.trim() === question.content)
        this.chatInput = '';
    } catch (error) {
      if (generation === this.chatGeneration)
        this.setChatStatus(question.id, 'failed', (error as Error).message || '请求失败，请重试');
    } finally {
      if (generation === this.chatGeneration) {
        this.chatPending = false;
        this.chatAI = null;
      }
    }
  }

  @Builder
  chatSheet() {
    Column({
      space: 12
    }) {
      Row() {
        Text('实验数据问答')
          .fontSize(20)
          .fontWeight(FontWeight.Medium)
          .fontColor('#25282D')
          .layoutWeight(1)
        Button('关闭')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(36)
          .fontSize(14)
          .backgroundColor('#ECEEF1')
          .fontColor('#2F63A6')
          .onClick(() => this.chatVisible = false)
      }.width('100%')
      Text(this.batch()?.name || '未选择批次')
        .fontSize(14)
        .fontColor('#717780')
        .maxLines(1)
        .textOverflow({
          overflow: TextOverflow.Ellipsis
        })
        .width('100%')
      Text(this.chatScope())
        .fontSize(13)
        .fontColor('#717780')
        .width('100%')
      Text(this.chatContext?.demo ? '演示数据，不代表真实实验结果。回答仅供参考。' : '回答仅供参考，请核对原始数据。')
        .fontSize(13)
        .fontColor('#94601D')
        .width('100%')
      Divider()
        .color('#E2E5E9')
      Scroll(this.chatScroller) {
        Column({
          space: 14
        }) {
          if (!this.chatMessages.length) {
            Text('可以询问数据趋势、最大值和最小值，或需要核对的记录。')
              .fontSize(14)
              .fontColor('#717780')
              .width('100%')
          }
          ForEach(this.chatMessages, (item: ChatMessage) => {
            Row() {
              Column({
                space: 6
              }) {
                Text(item.role === 'user' ? '我' : 'AI')
                  .fontSize(12)
                  .fontColor('#717780')
                  .width('100%')
                Text(item.role === 'assistant' ? plainChatText(item.content) : item.content)
                  .fontSize(15)
                  .fontColor('#25282D')
                  .width('100%')
                  .copyOption(CopyOptions.InApp)
                if (item.error) {
                  Text(item.error)
                    .fontSize(13)
                    .fontColor('#B45309')
                    .width('100%')
                  if (item.id === this.chatMessages[this.chatMessages.length - 1]?.id) {
                    Button('重试')
                      .type(ButtonType.Normal)
                      .borderRadius(8)
                      .fontSize(13)
                      .height(36)
                      .backgroundColor('#F5F6F8')
                      .fontColor('#2F63A6')
                      .enabled(!this.chatPending && !this.loading)
                      .onClick(() => this.requestChatAnswer(item))
                  }
                }
              }.padding(12)
                .width('90%')
                .borderRadius(8)
                .backgroundColor(item.role === 'user' ? '#ECEEF1' : '#F5F6F8')
            }.width('100%')
              .justifyContent(item.role === 'user' ? FlexAlign.End : FlexAlign.Start)
          }, (item: ChatMessage) => item.id)
        }.width('100%')
      }.layoutWeight(1)
        .width('100%')
        .backgroundColor(Color.White)
        .scrollBar(BarState.Off)
      if (this.chatPending) {
        Text('正在回答…')
          .fontSize(13)
          .fontColor('#717780')
          .width('100%')
      }
      Divider()
        .color('#E2E5E9')
      Row({
        space: 10
      }) {
        TextArea({
          text: this.chatInput,
          placeholder: '输入你想了解的问题'
        })
          .fontSize(15)
          .height(80)
          .layoutWeight(1)
          .borderRadius(8)
          .backgroundColor('#F2F3F5')
          .maxLength(8000)
          .enabled(!this.chatPending)
          .onChange((text) => this.chatInput = text)
        Button(this.chatPending ? '回答中…' : '发送')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(44)
          .fontSize(15)
          .backgroundColor('#2F63A6')
          .fontColor(Color.White)
          .enabled(!!this.chatInput.trim() && !this.chatPending && !this.loading && !!this.batch())
          .onClick(() => this.sendChatQuestion())
      }.width('100%')
    }.width('100%')
      .height('100%')
      .padding({
        left: 20,
        right: 20,
        top: 12,
        bottom: 20
      })
      .backgroundColor(Color.White)
  }

  private foregroundChanged(): void {
    if (!this.foreground) {
      this.ai?.cancel();
      this.cancelChat();
      this.chatVisible = false;
    }
  }

  onPageShow(): void {
    this.visible = true;
    this.reload();
  }

  onPageHide(): void {
    this.cancelChat();
    this.chatVisible = false;
    this.visible = false;
    this.ai?.cancel();
  }

  aboutToDisappear(): void {
    this.cancelChat();
    this.visible = false;
    this.ai?.cancel();
  }

  private batch(): Batch | null {
    return this.batches.find((item) => item.id === this.batchId) || null;
  }

  private filtered(): LabRecord[] {
    return filterRecords(this.records, this.batchId, {
      range: this.range,
      metricId: this.metricId,
      chartType: this.chartType
    });
  }

  private metrics(type: string = this.chartType): MetricOption[] {
    const batch = this.batch();
    if (!batch)
      return [];
    const result: MetricOption[] = batch.schema.fields.filter((field) => field.kind === (type === 'pie' ? 'category' : 'number'))
      .map((field): MetricOption => ({
        id: field.id,
        name: field.name,
        unit: field.unit
      }));
    if (type === 'line')
      batch.schema.formulas.forEach((formula: Formula) => result.push({
        id: formula.id,
        name: formula.name,
        unit: formula.unit
      }));
    return result;
  }

  private metricName(id: string = this.metricId, type: string = this.chartType): string {
    const option = this.metrics(type)
      .find((item) => item.id === id);
    return option ? `${option.name}${option.unit ? ` (${option.unit})` : ''}` : '请选择指标';
  }

  private recordSummary(record: LabRecord): string {
    const field = this.batch()?.schema.fields.find((item) => item.id === this.metricId);
    const result = field ? valueOf(record.values, field.id) || '未填写'
      : metric(record, this.batch()!, this.metricId).error || displayNumber(metric(record, this.batch()!, this.metricId)
        .value);
    return `${this.metricName()}：${result}`;
  }

  private rangeName(range: string = this.range): string {
    return ['全部记录', '最近3天', '最近7天', '最近20条', '最近100条'][['all', '3d', '7d', '20', '100'].indexOf(range)] || '全部记录';
  }

  private resetMetric(): void {
    const options = this.metrics();
    if (!options.some((item) => item.id === this.metricId))
      this.metricId = options.length ? options[0].id : '';
  }

  private async reload(): Promise<void> {
    this.loading = true;
    try {
      await labStore.init(this.getUIContext()
        .getHostContext() as common.UIAbilityContext);
      this.template = await labStore.template();
      this.batches = await labStore.batches();
      if (!this.batches.some((item) => item.id === this.batchId))
        this.batchId = this.batches.length ? this.batches[0].id : '';
      this.records = this.batchId ? await labStore.records(this.batchId) : [];
      const config = await labStore.apiConfig();
      this.endpoint = config.endpoint;
      this.model = config.model;
      this.protocol = config.protocol;
      this.apiKey = labStore.sessionKey;
      if (labStore.keyError)
        this.message = labStore.keyError;
      this.resetMetric();
      this.ready = true;
    } catch (error) {
      this.message = `读取失败：${(error as Error).message}`;
      this.ready = false;
    }
    finally {
      this.loading = false;
    }
  }

  private async selectBatch(id: string): Promise<void> {
    if (this.busy || this.loading)
      return;
    this.loading = true;
    try {
      const records = await labStore.records(id);
      this.batchId = id;
      this.records = records;
      this.resetMetric();
    }
    catch (error) {
      this.message = (error as Error).message;
    }
    finally {
      this.loading = false;
    }
  }

  private async createBatch(demo: boolean = false): Promise<void> {
    if (this.busy || !this.ready)
      return;
    this.busy = true;
    try {
      const batch = demo ? await labStore.createDemo() : await labStore.createBatch(this.batchName, this.batchNote, this.template);
      this.batches = [batch, ...this.batches];
      this.batchId = batch.id;
      this.records = await labStore.records(batch.id);
      this.batchName = '';
      this.batchNote = '';
      this.chartType = 'line';
      this.resetMetric();
      this.message = demo ? '已载入24条演示数据，不代表真实实验结果。' : '批次已创建，可以开始记录。';
      if (demo)
        this.tab = 1;
    } catch (error) {
      this.message = (error as Error).message;
    }
    finally {
      this.busy = false;
    }
  }

  private openRecord(id: string = ''): void {
    if (this.batchId && !this.loading && !this.busy)
      this.getUIContext()
        .getRouter()
        .pushUrl({
          url: 'pages/RecordEditor',
          params: {
            batchId: this.batchId,
            recordId: id
          }
        })
        .catch(() => {
          this.message = '页面打开失败，请重试';
        });
  }

  private deleteRecord(record: LabRecord): void {
    this.getUIContext()
      .showAlertDialog({
        title: '删除这条记录？',
        message: `${localTime(record.sampledAt)}\n删除后无法恢复。`,
        primaryButton: {
          value: '取消',
          action: () => { }
        },
        secondaryButton: {
          value: '删除',
          action: () => this.performDelete(record)
        }
      });
  }

  private async performDelete(record: LabRecord): Promise<void> {
    if (this.busy)
      return;
    this.busy = true;
    try {
      await labStore.deleteRecord(record);
      this.records = this.records.filter((item) => item.id !== record.id);
    }
    catch (error) {
      this.message = (error as Error).message;
    }
    finally {
      this.busy = false;
    }
  }

  private askDeleteBatch(batch: Batch): void {
    if (this.busy || this.loading) {
      return;
    }
    this.getUIContext()
      .showAlertDialog({
        title: '删除整个批次？',
        message: `“${batch.name}”的所有实验记录、变色记录和现场图片将被删除，无法恢复。实验模板和其他批次保留。`,
        primaryButton: {
          value: '取消',
          action: () => { }
        },
        secondaryButton: {
          value: '删除批次',
          action: () => this.performDeleteBatch(batch.id)
        }
      });
  }

  private async performDeleteBatch(id: string): Promise<void> {
    if (this.busy || this.loading) {
      return;
    }
    this.busy = true;
    try {
      const paths = await labStore.deleteBatch(id);
      const failed = removeCameraPhotos(this.getUIContext()
        .getHostContext() as common.UIAbilityContext, paths);
      await this.reload();
      this.message = failed ? `批次已删除，有 ${failed} 张图片未能清理` : '批次已删除';
    } catch (error) {
      this.message = (error as Error).message;
    } finally {
      this.busy = false;
    }
  }

  private askSumExample(): void {
    this.getUIContext()
      .showAlertDialog({
        title: '填写求和示例？',
        message: '将空批次改为“第一段时间、第二段时间、求和公式”，保存一条 10 + 20 = 30 的教学记录。若当前模板与该批次一致，也更新模板。其他批次保留。',
        primaryButton: {
          value: '取消',
          action: () => { }
        },
        secondaryButton: {
          value: '填写示例',
          action: () => this.performSumExample()
        }
      });
  }

  private async performSumExample(): Promise<void> {
    if (this.busy || this.loading || !this.batchId) {
      return;
    }
    this.busy = true;
    try {
      await labStore.fillSumExample(this.batchId);
      this.metricId = '';
      await this.reload();
      this.tab = 1;
      this.message = '示例已填写：输入 10 和 20，求和结果为 30 min。可在实验配置查看字段和公式。';
    } catch (error) {
      this.message = (error as Error).message;
    } finally {
      this.busy = false;
    }
  }

  private config(): ApiConfig {
    return normalizeApiConfig({
      endpoint: this.endpoint,
      model: this.model,
      protocol: this.protocol
    });
  }

  private changeEndpoint(text: string): void {
    this.editingApi = true;
    this.endpoint = text;
    if (isStepPlan(text)) {
      this.protocol = 'openai';
      if (!this.model.trim())
        this.model = STEP_PLAN_MODEL;
    }
  }

  private async saveSettings(): Promise<void> {
    if (this.busy || !this.ready)
      return;
    this.busy = true;
    try {
      const config = this.config();
      await labStore.saveApiConfig(config, this.apiKey);
      this.endpoint = config.endpoint;
      this.model = config.model;
      this.protocol = config.protocol;
      this.editingApi = false;
      this.message = '配置已保存，下次打开自动读取。需要时可在这里修改。';
    }
    catch (error) {
      this.message = (error as Error).message;
    }
    finally {
      this.busy = false;
    }
  }

  private async testConnection(): Promise<void> {
    if (this.busy || !this.ready || this.loading)
      return;
    const batch = this.batch();
    const schema = batch ? batch.schema : this.template;
    if (!schema.fields.some((field) => field.kind === 'number') && !schema.formulas.length) {
      this.message = '请先配置数值字段或载入演示批次，再测试连接。';
      return;
    }
    this.busy = true;
    try {
      this.ai = new LabAI(this.config(), this.apiKey.trim());
      await this.ai.parseQuery('查看当前批次最近20条记录，展示第一个数值指标的折线图', schema);
      if (this.visible)
        this.message = '接口测试成功。修改的参数需点击保存。';
    } catch (error) {
      if (this.visible)
        this.message = (error as Error).message;
    } finally {
      this.busy = false;
    }
  }

  private points(): ChartPoint[] {
    const batch = this.batch();
    if (!batch)
      return [];
    return this.filtered()
      .slice()
      .reverse()
      .map((record): ChartPoint => ({
        time: record.sampledAt,
        value: metric(record, batch, this.metricId).value,
        label: this.metricName()
      }));
  }

  private summary(): string {
    const batch = this.batch();
    if (!batch)
      return '';
    if (this.chartType === 'pie')
      return `按类别记录数量计算占比，空类别不计入；共${this.filtered().length}条记录。`;
    const result = statistics(this.filtered(), batch, this.metricId);
    return `有效 ${result.count} 条 / 共 ${this.filtered().length} 条\n平均 ${displayNumber(result.average)}    最小 ${displayNumber(result.min)}    最大 ${displayNumber(result.max)}`;
  }

  @Builder
  home() {
    Column({
      space: 24
    }) {
      Row({
        space: 12
      }) {
        Column({
          space: 6
        }) {
          Text(this.template.name)
            .fontSize(20)
            .fontWeight(FontWeight.Medium)
            .fontColor('#25282D')
            .width('100%')
          Text(`${this.template.fields.length} 个字段 / ${this.template.formulas.length} 个公式`)
            .fontSize(14)
            .fontColor('#717780')
        }.layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        Button('配置')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .fontSize(15)
          .backgroundColor('#ECEEF1')
          .fontColor('#2F63A6')
          .enabled(this.ready && !this.busy)
          .onClick(() => this.getUIContext()
            .getRouter()
            .pushUrl({
              url: 'pages/Configure'
            })
            .catch(() => {
              this.message = '页面打开失败，请重试';
            }))
      }.width('100%')
      Divider()
        .color('#E2E5E9')
      if (this.batch()) {
        Column({
          space: 12
        }) {
          Row() {
            Text('当前批次')
              .fontSize(14)
              .fontColor('#717780')
              .layoutWeight(1)
            Text(this.batch()!.demo ? '演示数据' : `${this.records.length} 条记录`)
              .fontSize(14)
              .fontColor(this.batch()!.demo ? '#94601D' : '#717780')
          }.width('100%')
          Text(this.batch()!.name)
            .fontSize(22)
            .fontWeight(FontWeight.Medium)
            .fontColor('#25282D')
            .width('100%')
          Text(`${localTime(this.batch()!.startedAt)} 开始`)
            .fontSize(14)
            .fontColor('#717780')
            .width('100%')
          if (this.batch()!.note)
            ExpandableText({
              text: this.batch()!.note,
              textSize: 14,
              color: '#555D68'
            })
              .width('100%')
          Row({
            space: 12
          }) {
            Button('新增记录')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .layoutWeight(1)
              .backgroundColor('#2F63A6')
              .enabled(!this.busy && !this.loading)
              .onClick(() => this.openRecord())
            Button('查看数据')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .layoutWeight(1)
              .backgroundColor('#ECEEF1')
              .fontColor('#2F63A6')
              .onClick(() => this.tab = 1)
          }.width('100%')
          if (!this.records.length) {
            Button('填写求和示例')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .width('100%')
              .backgroundColor('#ECEEF1')
              .fontColor('#2F63A6')
              .enabled(!this.busy && !this.loading)
              .onClick(() => this.askSumExample())
          }
          Button('摄像头 · 变色监测')
            .type(ButtonType.Normal)
            .borderRadius(8)
            .height(42)
            .fontSize(15)
            .width('100%')
            .backgroundColor('#ECEEF1')
            .fontColor('#2F63A6')
            .enabled(!this.busy && !this.loading)
            .onClick(() => this.getUIContext()
              .getRouter()
              .pushUrl({
                url: 'pages/CameraMonitor',
                params: {
                  batchId: this.batchId
                }
              })
              .catch(() => {
                this.message = '监测页面打开失败，请重试';
              }))
        }.width('100%')
      }
      Divider()
        .color('#E2E5E9')
      Column({
        space: 12
      }) {
        Text('新建批次')
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .width('100%')
        TextInput({
          text: this.batchName,
          placeholder: '批次名称'
        })
          .borderRadius(8)
          .backgroundColor('#F2F3F5')
          .fontSize(16)
          .onChange((text) => this.batchName = text)
        TextInput({
          text: this.batchNote,
          placeholder: '备注（选填）'
        })
          .borderRadius(8)
          .backgroundColor('#F2F3F5')
          .fontSize(16)
          .onChange((text) => this.batchNote = text)
        Button('创建批次')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .fontSize(15)
          .width('100%')
          .backgroundColor('#ECEEF1')
          .fontColor('#2F63A6')
          .enabled(this.ready && !this.busy)
          .onClick(() => this.createBatch())
      }.width('100%')
      Column({
        space: 16
      }) {
        Text('批次记录')
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .width('100%')
        if (!this.batches.length)
          Text('还没有批次。填写名称后创建，或到设置中添加演示数据。')
            .fontSize(14)
            .fontColor('#717780')
            .width('100%')
        ForEach(this.batches, (batch: Batch) => {
          Column({
            space: 12
          }) {
            Row({
              space: 12
            }) {
              Column({
                space: 6
              }) {
                Text(`${batch.demo ? '[演示] ' : ''}${batch.name}`)
                  .fontSize(16)
                  .fontColor('#25282D')
                  .width('100%')
                Text(localTime(batch.startedAt))
                  .fontSize(13)
                  .fontColor('#717780')
              }.layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              Button(batch.id === this.batchId ? '当前' : '打开')
                .type(ButtonType.Normal)
                .borderRadius(8)
                .height(42)
                .fontSize(15)
                .backgroundColor('#ECEEF1')
                .fontColor('#2F63A6')
                .enabled(!this.busy && !this.loading)
                .onClick(() => this.selectBatch(batch.id))
              Button('删除')
                .type(ButtonType.Normal)
                .borderRadius(8)
                .height(42)
                .fontSize(15)
                .backgroundColor('#FFF1F2')
                .fontColor('#BE123C')
                .enabled(!this.busy && !this.loading)
                .onClick(() => this.askDeleteBatch(batch))
            }.width('100%')
            Divider()
              .color('#E2E5E9')
          }.width('100%')
        }, (batch: Batch) => batch.id)
      }.width('100%')
    }.width('100%')
      .alignItems(HorizontalAlign.Start)
  }

  @Builder
  analysis() {
    Column({
      space: 16
    }) {
      if (this.batches.length) {
        Column({
          space: 12
        }) {
          Select(this.batches.map((batch: Batch): SelectOption => ({
            value: `${batch.demo ? '[演示] ' : ''}${batch.name}`
          })))
            .borderRadius(8)
            .backgroundColor('#F2F3F5')
            .font({
              size: 15
            })
            .height(42)
            .width('100%')
            .selected(this.batches.findIndex((batch) => batch.id === this.batchId))
            .value(this.batch()?.name || '选择批次')
            .enabled(!this.busy && !this.loading)
            .onSelect((index) => this.selectBatch(this.batches[index].id))
          Row({
            space: 8
          }) {
            Select([{
              value: '全部记录'
            }, {
              value: '最近3天'
            }, {
              value: '最近7天'
            }, {
              value: '最近20条'
            }, {
              value: '最近100条'
            }])
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .font({
                size: 15
              })
              .height(42)
              .selected(['all', '3d', '7d', '20', '100'].indexOf(this.range))
              .value(this.rangeName())
              .onSelect((index) => {
                this.range = ['all', '3d', '7d', '20', '100'][index];
              })
            Button('新增')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .backgroundColor('#2F63A6')
              .enabled(!this.busy && !this.loading)
              .onClick(() => this.openRecord())
          }.width('100%')
            .justifyContent(FlexAlign.SpaceBetween)
          Row({
            space: 8
          }) {
            Button('折线图')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .backgroundColor(this.chartType === 'line' ? '#2F63A6' : '#ECEEF1')
              .fontColor(this.chartType === 'line' ? Color.White : '#353A42')
              .onClick(() => {
                this.chartType = 'line';
                this.resetMetric();
              })
            if (this.metrics('pie').length)
              Button('类别饼图')
                .type(ButtonType.Normal)
                .borderRadius(8)
                .height(42)
                .fontSize(15)
                .backgroundColor(this.chartType === 'pie' ? '#2F63A6' : '#ECEEF1')
                .fontColor(this.chartType === 'pie' ? Color.White : '#353A42')
                .onClick(() => {
                  this.chartType = 'pie';
                  this.resetMetric();
                })
          }.width('100%')
          if (this.metrics().length)
            Select(this.metrics()
              .map((item: MetricOption): SelectOption => ({
                value: `${item.name} ${item.unit}`
              })))
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .font({
                size: 15
              })
              .height(42)
              .width('100%')
              .selected(this.metrics()
                .findIndex((item) => item.id === this.metricId))
              .value(this.metricName())
              .onSelect((index) => {
                this.metricId = this.metrics()[index].id;
              })
          else
            Text('当前模板没有可绘制的指标。')
              .fontSize(13)
              .fontColor('#717780')
        }.padding({
          bottom: 20
        })
          .border({
            width: {
              bottom: 1
            },
            color: '#E2E5E9'
          })
          .width('100%')
        if (this.batch()?.demo)
          Text('演示数据，不代表真实实验结果')
            .fontSize(13)
            .fontColor('#B45309')
        if (this.metricId) {
          Text(this.summary())
            .fontSize(14)
            .fontColor('#353A42')
            .width('100%')
          LabChart({
            points: this.points(),
            groups: categories(this.filtered(), this.metricId),
            chartType: this.chartType,
            title: this.metricName()
          })
        }
        Text(`记录列表 · ${this.filtered().length}条`)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .width('100%')
        if (!this.filtered().length)
          Text('当前筛选没有记录。')
            .fontSize(14)
            .fontColor('#717780')
        ForEach(this.filtered(), (record: LabRecord) => {
          Column({
            space: 10
          }) {
            Row({
              space: 8
            }) {
              Text(`${localTime(record.sampledAt)} · ${this.recordSummary(record)}`)
                .fontSize(14)
                .maxLines(1)
                .textOverflow({
                  overflow: TextOverflow.Ellipsis
                })
                .layoutWeight(1)
              Button(this.expandedRecords.includes(record.id) ? '收起' : '展开')
                .type(ButtonType.Normal)
                .fontSize(13)
                .height(36)
                .backgroundColor(Color.Transparent)
                .fontColor('#2F63A6')
                .onClick(() => this.expandedRecords = this.expandedRecords.includes(record.id)
                  ? this.expandedRecords.filter((id) => id !== record.id) : [...this.expandedRecords, record.id])
            }.width('100%')
            if (this.expandedRecords.includes(record.id)) {
              Text(`来源：${record.source} · 保存于 ${localTime(record.savedAt)}`)
                .fontSize(13)
                .fontColor('#717780')
                .width('100%')
              if (this.batch()) {
                ForEach(this.batch()!.schema.fields, (field: LabField) => {
                  Text(`${field.name}：${valueOf(record.values, field.id) || '未填写'} ${field.unit}`)
                    .fontSize(13)
                    .fontColor('#555D68')
                    .width('100%')
                }, (field: LabField) => field.id)
                ForEach(this.batch()!.schema.formulas, (formula: Formula) => {
                  Text(`${formula.name}：${metric(record, this.batch()!, formula.id).error || displayNumber(metric(record, this.batch()!, formula.id)
                    .value)} ${formula.unit}`)
                    .fontSize(13)
                    .fontColor('#2F63A6')
                    .width('100%')
                }, (formula: Formula) => formula.id)
              }
              Row({
                space: 10
              }) {
                Button('修改')
                  .type(ButtonType.Normal)
                  .borderRadius(8)
                  .height(42)
                  .fontSize(15)
                  .backgroundColor('#ECEEF1')
                  .fontColor('#2F63A6')
                  .enabled(!this.busy)
                  .onClick(() => this.openRecord(record.id))
                Button('删除')
                  .type(ButtonType.Normal)
                  .borderRadius(8)
                  .height(42)
                  .fontSize(15)
                  .backgroundColor('#FFF1F2')
                  .fontColor('#BE123C')
                  .enabled(!this.busy)
                  .onClick(() => this.deleteRecord(record))
              }.width('100%')
            }
          }.padding({
            bottom: 20
          })
            .border({
              width: {
                bottom: 1
              },
              color: '#E2E5E9'
            })
            .width('100%')
        }, (record: LabRecord) => `${record.id}_${record.sampledAt}_${JSON.stringify(record.values)}`)
      } else
        Text('先在实验页创建批次，或在设置中载入演示数据。')
          .fontSize(14)
          .fontColor('#717780')
    }.width('100%')
  }

  @Builder
  settings() {
    Column({
      space: 16
    }) {
      Column({
        space: 12
      }) {
        Text('模型连接')
          .fontSize(20)
          .fontWeight(FontWeight.Medium)
          .width('100%')
        Text(this.editingApi ? '修改后点击保存。' : this.endpoint ? '配置已保存，需要时可修改。' : '填写一次并保存，后续自动读取。')
          .fontSize(13)
          .fontColor('#717780')
          .width('100%')
        if (this.endpoint && !this.editingApi) {
          Text(this.endpoint)
            .fontSize(14)
            .fontColor('#555D68')
            .width('100%')
          Text(`${this.model || '未指定模型'} · ${this.protocol === 'openai' ? 'Chat Completions' : '自定义结构化接口'}`)
            .fontSize(13)
            .fontColor('#717780')
            .width('100%')
          Text(this.apiKey ? 'API 密钥已保存' : 'API 密钥未填写，点击“修改配置”补充后保存')
            .fontSize(13)
            .fontColor('#717780')
            .width('100%')
        }
        if (!this.endpoint || this.editingApi) {
          Text('请求地址')
            .fontSize(14)
            .fontColor('#555D68')
            .width('100%')
          TextInput({
            text: this.endpoint,
            placeholder: 'HTTPS基础地址或完整请求地址'
          })
            .borderRadius(8)
            .backgroundColor('#F2F3F5')
            .fontSize(16)
            .enabled(!this.busy)
            .onChange((text) => this.changeEndpoint(text))
          Text('兼容接口会自动补全请求路径。')
            .fontSize(13)
            .fontColor('#717780')
            .width('100%')
          Text('接口类型')
            .fontSize(14)
            .fontColor('#555D68')
            .width('100%')
          Select([{
            value: '自定义结构化接口'
          }, {
            value: 'Chat Completions兼容接口'
          }])
            .borderRadius(8)
            .backgroundColor('#F2F3F5')
            .font({
              size: 15
            })
            .height(42)
            .width('100%')
            .selected(this.protocol === 'structured' ? 0 : 1)
            .value(this.protocol === 'structured' ? '自定义结构化接口' : 'Chat Completions兼容接口')
            .enabled(!this.busy)
            .onSelect((index) => this.protocol = index === 0 ? 'structured' : 'openai')
          Text('模型名称')
            .fontSize(14)
            .fontColor('#555D68')
            .width('100%')
          TextInput({
            text: this.model,
            placeholder: '模型名称（兼容接口必填）'
          })
            .borderRadius(8)
            .backgroundColor('#F2F3F5')
            .fontSize(16)
            .enabled(!this.busy)
            .onChange((text) => this.model = text)
          Text('API Key')
            .fontSize(14)
            .fontColor('#555D68')
            .width('100%')
          TextInput({
            text: this.apiKey,
            placeholder: 'Bearer API Key（保存后自动读取）'
          })
            .borderRadius(8)
            .backgroundColor('#F2F3F5')
            .fontSize(16)
            .type(InputType.Password)
            .enabled(!this.busy)
            .onChange((text) => this.apiKey = text)
          Text('密钥保存在设备加密存储中。更换时修改并保存；清空后保存可移除。')
            .fontSize(13)
            .fontColor('#717780')
            .width('100%')
        }
        Row({
          space: 10
        }) {
          if (!this.endpoint || this.editingApi) {
            Button('保存参数')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .layoutWeight(1)
              .backgroundColor('#2F63A6')
              .enabled(this.ready && !this.busy)
              .onClick(() => this.saveSettings())
          } else {
            Button('修改配置')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .layoutWeight(1)
              .backgroundColor('#2F63A6')
              .enabled(this.ready && !this.busy)
              .onClick(() => this.editingApi = true)
          }
          Button('测试接口')
            .type(ButtonType.Normal)
            .borderRadius(8)
            .height(42)
            .fontSize(15)
            .layoutWeight(1)
            .backgroundColor('#ECEEF1')
            .fontColor('#2F63A6')
            .enabled(this.ready && !this.busy)
            .onClick(() => this.testConnection())
        }.width('100%')
      }.padding({
        bottom: 20
      })
        .border({
          width: {
            bottom: 1
          },
          color: '#E2E5E9'
        })
        .width('100%')
      Column({
        space: 12
      }) {
        Text('实验模板')
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .width('100%')
        Button('编辑实验模板')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .fontSize(15)
          .width('100%')
          .backgroundColor('#ECEEF1')
          .fontColor('#2F63A6')
          .enabled(this.ready && !this.busy)
          .onClick(() => this.getUIContext()
            .getRouter()
            .pushUrl({
              url: 'pages/Configure'
            })
            .catch(() => {
              this.message = '页面打开失败，请重试';
            }))
        Text('演示批次含 24 条模拟记录，不代表真实实验结果，也不修改现有模板。')
          .fontSize(13)
          .fontColor('#717780')
          .width('100%')
        Button('创建演示批次（24条）')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .fontSize(15)
          .width('100%')
          .backgroundColor('#ECEEF1')
          .fontColor('#2F63A6')
          .enabled(this.ready && !this.busy)
          .onClick(() => this.createBatch(true))
      }.padding({
        bottom: 20
      })
        .border({
          width: {
            bottom: 1
          },
          color: '#E2E5E9'
        })
        .width('100%')
    }.width('100%')
  }

  build() {
    Column() {
      Row() {
        Text(['实验记录', '数据分析', '设置'][this.tab])
          .fontSize(26)
          .fontWeight(FontWeight.Medium)
          .fontColor('#25282D')
          .layoutWeight(1)
      }.width('100%')
        .padding({
          left: 24,
          right: 24,
          top: 22,
          bottom: 20
        })
      if (this.loading)
        Text('正在读取…')
          .fontSize(14)
          .fontColor('#717780')
          .width('100%')
          .padding({
            left: 24,
            bottom: 12
          })
      if (this.message)
        Text(this.message)
          .fontSize(14)
          .fontColor('#94601D')
          .padding(12)
          .backgroundColor('#FFF7EB')
          .width('100%')
      if (!this.ready && !this.loading)
        Button('重试读取')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .fontSize(15)
          .onClick(() => this.reload())
          .backgroundColor('#2F63A6')
      Scroll() {
        Column() {
          if (this.tab === 0)
            this.home()
          else
            if (this.tab === 1)
              this.analysis()
            else
              this.settings()
        }.width('100%')
          .padding({
            left: 24,
            right: 24,
            top: this.tab === 0 || this.tab === 1 ? 20 : 0,
            bottom: 28
          })
      }.layoutWeight(1)
        .width('100%')
        .backgroundColor(Color.White)
        .scrollBar(BarState.Off)
      if (this.tab === 1) {
        Row() {
          Button('问问 AI')
            .type(ButtonType.Normal)
            .borderRadius(8)
            .height(44)
            .fontSize(15)
            .width('100%')
            .backgroundColor('#2F63A6')
            .fontColor(Color.White)
            .enabled(this.ready && !this.loading && !this.busy && !!this.batch())
            .onClick(() => this.openChat())
            .bindSheet($$this.chatVisible, this.chatSheet(), {
              height: SheetSize.LARGE,
              preferType: SheetType.BOTTOM,
              showClose: false,
              dragBar: true,
              backgroundColor: Color.White,
              keyboardAvoidMode: SheetKeyboardAvoidMode.RESIZE_ONLY
            })
        }.width('100%')
          .padding({
            left: 24,
            right: 24,
            top: 8,
            bottom: 12
          })
      }
      Divider()
        .color('#E2E5E9')
      Row() {
        ForEach(['实验', '数据', '设置'], (label: string, index: number) => {
          Column({
            space: 8
          }) {
            Text(label)
              .fontSize(16)
              .fontWeight(this.tab === index ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.tab === index ? '#2F63A6' : '#717780')
            Rect()
              .width(20)
              .height(3)
              .radius(1)
              .fill(this.tab === index ? '#2F63A6' : Color.Transparent)
          }.layoutWeight(1)
            .height(60)
            .justifyContent(FlexAlign.Center)
            .accessibilityText(label)
            .onClick(() => {
              this.tab = index;
              this.message = '';
            })
        }, (label: string) => label)
      }.width('100%')
        .backgroundColor(Color.White)
        .padding({
          bottom: 8
        })
    }.width('100%')
      .height('100%')
      .backgroundColor('#F5F6F8')
  }
}
