#import "PerformanceLabViewController.h"
#ifndef TD_BEHAVIOR_BENCHMARK_BASELINE
#define TD_BEHAVIOR_BENCHMARK_BASELINE 0
#endif

#if !TD_BEHAVIOR_BENCHMARK_BASELINE
#import <TDBehavior/TDBehavior.h>
#endif
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <sys/sysctl.h>
#import <stdlib.h>
#import <time.h>

static const NSInteger TDPerformanceScenarioCount = 11;

static uint64_t TDPerformanceWallMilliseconds(void) {
    return (uint64_t)llround(CACurrentMediaTime() * 1000.0);
}

static uint64_t TDPerformanceCPUMilliseconds(void) {
    struct timespec value = {0, 0};
    if (clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &value) != 0) return 0;
    return (uint64_t)value.tv_sec * 1000ULL + (uint64_t)value.tv_nsec / 1000000ULL;
}

static uint64_t TDPerformanceMemoryKilobytes(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t result = task_info(mach_task_self(), TASK_VM_INFO,
        (task_info_t)&info, &count);
    return result == KERN_SUCCESS ? info.phys_footprint / 1024ULL : 0;
}

static NSString *TDPerformanceMachineName(void) {
    size_t size = 0;
    if (sysctlbyname("hw.machine", NULL, &size, NULL, 0) != 0 || size == 0) {
        return UIDevice.currentDevice.model ?: @"iPhone";
    }
    char *machine = calloc(size, sizeof(char));
    if (!machine) return UIDevice.currentDevice.model ?: @"iPhone";
    NSString *name = nil;
    if (sysctlbyname("hw.machine", machine, &size, NULL, 0) == 0) {
        name = [NSString stringWithUTF8String:machine];
    }
    free(machine);
    return name.length > 0 ? name : (UIDevice.currentDevice.model ?: @"iPhone");
}

static double TDPerformancePercentile(NSArray<NSNumber *> *sortedValues, double percentile) {
    if (sortedValues.count == 0) return 0;
    NSInteger index = (NSInteger)ceil(percentile * sortedValues.count) - 1;
    index = MAX(0, MIN((NSInteger)sortedValues.count - 1, index));
    return sortedValues[index].doubleValue;
}

static NSInteger TDPerformanceCountAbove(NSArray<NSNumber *> *values, double threshold) {
    NSInteger count = 0;
    for (NSNumber *value in values) if (value.doubleValue > threshold) count++;
    return count;
}

@interface TDPerformanceSnapshot : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) uint64_t wallStart;
@property (nonatomic, assign) uint64_t cpuStart;
@property (nonatomic, assign) uint64_t memoryStart;
@property (nonatomic, assign) NSUInteger frameStart;
@end

@implementation TDPerformanceSnapshot
@end

@interface TDPerformanceRecorder : NSObject
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *frameIntervals;
@property (nonatomic, assign) CFTimeInterval lastTimestamp;
@property (nonatomic, assign) CFTimeInterval lastMemoryTimestamp;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *memorySamples;
@end

@implementation TDPerformanceRecorder

- (instancetype)init {
    self = [super init];
    if (self) {
        _frameIntervals = [NSMutableArray array];
        _memorySamples = [NSMutableArray array];
    }
    return self;
}

- (void)startFrames {
    if (self.displayLink) return;
    self.lastTimestamp = 0;
    self.lastMemoryTimestamp = 0;
    [self.memorySamples addObject:@(TDPerformanceMemoryKilobytes())];
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(frame:)];
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stopFrames {
    [self.displayLink invalidate];
    self.displayLink = nil;
}

- (void)frame:(CADisplayLink *)displayLink {
    if (self.lastTimestamp > 0) {
        [self.frameIntervals addObject:@((displayLink.timestamp - self.lastTimestamp) * 1000.0)];
    }
    if (self.lastMemoryTimestamp == 0 || displayLink.timestamp - self.lastMemoryTimestamp >= 1.0) {
        [self.memorySamples addObject:@(TDPerformanceMemoryKilobytes())];
        self.lastMemoryTimestamp = displayLink.timestamp;
    }
    self.lastTimestamp = displayLink.timestamp;
}

- (TDPerformanceSnapshot *)begin:(NSString *)name {
    TDPerformanceSnapshot *snapshot = [[TDPerformanceSnapshot alloc] init];
    snapshot.name = name;
    snapshot.wallStart = TDPerformanceWallMilliseconds();
    snapshot.cpuStart = TDPerformanceCPUMilliseconds();
    snapshot.memoryStart = TDPerformanceMemoryKilobytes();
    snapshot.frameStart = self.frameIntervals.count;
    return snapshot;
}

- (NSDictionary *)frameMetrics:(NSArray<NSNumber *> *)values {
    NSArray<NSNumber *> *sorted = [values sortedArrayUsingSelector:@selector(compare:)];
    return @{
        @"frames": @(sorted.count),
        @"jank_24ms": @(TDPerformanceCountAbove(sorted, 24.0)),
        @"jank_32ms": @(TDPerformanceCountAbove(sorted, 32.0)),
        @"frozen_700ms": @(TDPerformanceCountAbove(sorted, 700.0)),
        @"p50_ms": @(TDPerformancePercentile(sorted, 0.50)),
        @"p90_ms": @(TDPerformancePercentile(sorted, 0.90)),
        @"p95_ms": @(TDPerformancePercentile(sorted, 0.95)),
        @"p99_ms": @(TDPerformancePercentile(sorted, 0.99)),
        @"max_frame_ms": sorted.lastObject ?: @0
    };
}

- (NSDictionary *)end:(TDPerformanceSnapshot *)snapshot {
    NSRange range = NSMakeRange(snapshot.frameStart,
        self.frameIntervals.count - snapshot.frameStart);
    NSMutableDictionary *result = [[self frameMetrics:
        [self.frameIntervals subarrayWithRange:range]] mutableCopy];
    result[@"name"] = snapshot.name;
    result[@"wall_ms"] = @(TDPerformanceWallMilliseconds() - snapshot.wallStart);
    result[@"cpu_ms"] = @(TDPerformanceCPUMilliseconds() - snapshot.cpuStart);
    result[@"memory_start_kb"] = @(snapshot.memoryStart);
    result[@"memory_end_kb"] = @(TDPerformanceMemoryKilobytes());
    return result;
}

- (NSDictionary *)overall {
    NSMutableDictionary *result = [[self frameMetrics:self.frameIntervals] mutableCopy];
    uint64_t memoryTotal = 0;
    uint64_t memoryPeak = 0;
    for (NSNumber *sample in self.memorySamples) {
        uint64_t value = sample.unsignedLongLongValue;
        memoryTotal += value;
        memoryPeak = MAX(memoryPeak, value);
    }
    result[@"memory_kb"] = @(TDPerformanceMemoryKilobytes());
    result[@"memory_average_kb"] = @(self.memorySamples.count > 0
        ? memoryTotal / self.memorySamples.count : 0);
    result[@"memory_peak_kb"] = @(memoryPeak);
    result[@"memory_sample_count"] = @(self.memorySamples.count);
    return result;
}

@end

@interface TDPerformanceDetailViewController : UIViewController
@property (nonatomic, copy) void (^completion)(void);
@end

@implementation TDPerformanceDetailViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = TDBackground();
    UILabel *eyebrow = TDLabel(@"SECURITY ACTIVITY", 12, UIFontWeightBold, TDBlue());
    UILabel *title = TDLabel(@"Session verification", 28, UIFontWeightBold, TDColor(0x102A56));
    UILabel *description = TDLabel(@"Reviewing account behavior and recent interaction signals.",
        15, UIFontWeightRegular, TDMuted());
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[eyebrow, title, description]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    [self.view addSubview:stack];
    for (NSInteger index = 1; index <= 6; index++) {
        UILabel *item = TDLabel([NSString stringWithFormat:@"%ld   Account activity signal", (long)index],
            15, UIFontWeightMedium, TDText());
        item.backgroundColor = UIColor.whiteColor;
        item.layer.cornerRadius = 10;
        item.clipsToBounds = YES;
        [item.heightAnchor constraintEqualToConstant:48].active = YES;
        [stack addArrangedSubview:item];
    }
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:40],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24]
    ]];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self.navigationController.topViewController != self) return;
        void (^completion)(void) = self.completion;
        [self.navigationController popViewControllerAnimated:YES];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ if (completion) completion(); });
    });
}

@end

@interface PerformanceLabViewController () <UIScrollViewDelegate>
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) UILabel *cpuValue;
@property (nonatomic, strong) UILabel *memoryValue;
@property (nonatomic, strong) UILabel *framesValue;
@property (nonatomic, strong) UILabel *collectValue;
@property (nonatomic, strong) UITextField *accountField;
@property (nonatomic, strong) UITextField *passwordField;
@property (nonatomic, strong) UIButton *touchTarget;
@property (nonatomic, strong) UIScrollView *feedScrollView;
@property (nonatomic, strong) UIView *edgeIndicator;
@property (nonatomic, strong) UIButton *runButton;
@property (nonatomic, strong) UIButton *detailsButton;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) TDPerformanceRecorder *recorder;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *scenarios;
@property (nonatomic, strong) NSDictionary *latestResult;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) NSInteger completedScenarios;
@property (nonatomic, assign) NSInteger navigationRemaining;
@property (nonatomic, strong) TDPerformanceSnapshot *navigationSnapshot;
@property (nonatomic, assign) uint64_t suiteWallStart;
@property (nonatomic, assign) uint64_t suiteCPUStart;
@property (nonatomic, assign) uint64_t suiteMemoryStart;
@property (nonatomic, assign) uint64_t collectCallMilliseconds;
@property (nonatomic, assign) UIInterfaceOrientationMask testOrientationMask;
@end

@implementation PerformanceLabViewController

- (void)viewDidLoad {
    [super viewDidLoad];
#if !TD_BEHAVIOR_BENCHMARK_BASELINE
    [TDDemoSDKClient initializeAndStart];
#endif
    self.view.backgroundColor = TDBackground();
    self.testOrientationMask = UIInterfaceOrientationMaskAllButUpsideDown;
    [self buildUI];
    if (self.autorun) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ [self runSuite]; });
    }
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return self.testOrientationMask;
}

- (BOOL)shouldAutorotate { return YES; }

- (UIView *)card {
    UIView *view = TDCard();
    view.layer.shadowOpacity = 0.04;
    view.layer.shadowRadius = 6;
    return view;
}

- (UIView *)metricLabel:(NSString *)title valueLabel:(UILabel **)valueLabel {
    UILabel *titleLabel = TDLabel(title, 12, UIFontWeightRegular, TDMuted());
    UILabel *value = TDLabel(@"—", 20, UIFontWeightBold, TDColor(0x102A56));
    *valueLabel = value;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, value]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 4;
    stack.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
    stack.layoutMarginsRelativeArrangement = YES;
    stack.backgroundColor = UIColor.whiteColor;
    stack.layer.cornerRadius = 12;
    return stack;
}

- (void)buildUI {
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    self.backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.backButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.backButton setTitle:@"Back" forState:UIControlStateNormal];
    self.backButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [self.backButton addTarget:self action:@selector(backTapped) forControlEvents:UIControlEventTouchUpInside];
    UILabel *headerTitle = TDLabel(@"Performance", 13, UIFontWeightBold, TDMuted());
    headerTitle.textAlignment = NSTextAlignmentRight;
    [header addSubview:self.backButton];
    [header addSubview:headerTitle];

    UIScrollView *page = [[UIScrollView alloc] init];
    page.translatesAutoresizingMaskIntoConstraints = NO;
    page.alwaysBounceVertical = YES;
    UIView *content = [[UIView alloc] init];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [page addSubview:content];

    UILabel *title = TDLabel(@"Behavior Performance Lab", 28, UIFontWeightBold, TDColor(0x102A56));
    UILabel *subtitle = TDLabel(@"Full SDK collection coverage with human-paced interactions",
        14, UIFontWeightRegular, TDMuted());

    UIView *progressCard = [self card];
    self.statusLabel = TDLabel(@"Ready to run the full behavior suite", 16, UIFontWeightBold, TDColor(0x102A56));
    self.progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressView.translatesAutoresizingMaskIntoConstraints = NO;
    self.progressView.progressTintColor = TDBlue();
    self.progressLabel = TDLabel(@"0 / 11 scenarios", 12, UIFontWeightRegular, TDMuted());
    UIStackView *progressStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.statusLabel, self.progressView, self.progressLabel]];
    progressStack.translatesAutoresizingMaskIntoConstraints = NO;
    progressStack.axis = UILayoutConstraintAxisVertical;
    progressStack.spacing = 12;
    [progressCard addSubview:progressStack];

    UILabel *cpuValue = nil;
    UILabel *memoryValue = nil;
    UILabel *framesValue = nil;
    UILabel *collectValue = nil;
    UIView *cpu = [self metricLabel:@"CPU time" valueLabel:&cpuValue];
    UIView *memory = [self metricLabel:@"App memory change" valueLabel:&memoryValue];
    UIView *frames = [self metricLabel:@"Slow frames" valueLabel:&framesValue];
    UIView *collect = [self metricLabel:@"Collect time" valueLabel:&collectValue];
    self.cpuValue = cpuValue;
    self.memoryValue = memoryValue;
    self.framesValue = framesValue;
    self.collectValue = collectValue;
    UIStackView *metricRow1 = [[UIStackView alloc] initWithArrangedSubviews:@[cpu, memory]];
    UIStackView *metricRow2 = [[UIStackView alloc] initWithArrangedSubviews:@[frames, collect]];
    for (UIStackView *row in @[metricRow1, metricRow2]) {
        row.translatesAutoresizingMaskIntoConstraints = NO;
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 12;
        row.distribution = UIStackViewDistributionFillEqually;
    }

    UIView *workspace = [self card];
    UILabel *workspaceTitle = TDLabel(@"Interaction workspace", 16, UIFontWeightBold, TDColor(0x102A56));
    self.accountField = TDTextField(@"Performance account", NO);
    self.passwordField = TDTextField(@"Performance password", YES);
    self.touchTarget = [UIButton buttonWithType:UIButtonTypeSystem];
    self.touchTarget.translatesAutoresizingMaskIntoConstraints = NO;
    [self.touchTarget setTitle:@"Touch & Pinch Test Surface" forState:UIControlStateNormal];
    [self.touchTarget setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.touchTarget.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    self.touchTarget.backgroundColor = TDBlue();
    self.touchTarget.layer.cornerRadius = 12;
    [self.touchTarget.heightAnchor constraintEqualToConstant:132].active = YES;
    [self.touchTarget addTarget:self action:@selector(touchTargetActivated) forControlEvents:UIControlEventTouchUpInside];
    UILabel *feedTitle = TDLabel(@"Scrollable Activity Feed", 14, UIFontWeightBold, TDColor(0x102A56));
    self.feedScrollView = [[UIScrollView alloc] init];
    self.feedScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.feedScrollView.backgroundColor = TDBackground();
    self.feedScrollView.delegate = self;
    UIStackView *feed = [[UIStackView alloc] init];
    feed.translatesAutoresizingMaskIntoConstraints = NO;
    feed.axis = UILayoutConstraintAxisVertical;
    for (NSInteger index = 1; index <= 80; index++) {
        UILabel *row = TDLabel([NSString stringWithFormat:@"Behavior activity %02ld", (long)index],
            14, UIFontWeightRegular, TDText());
        row.backgroundColor = index % 2 == 0 ? UIColor.whiteColor : TDBackground();
        [row.heightAnchor constraintEqualToConstant:40].active = YES;
        [feed addArrangedSubview:row];
    }
    [self.feedScrollView addSubview:feed];
    UIStackView *workspaceStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        workspaceTitle, self.accountField, self.passwordField, self.touchTarget,
        feedTitle, self.feedScrollView]];
    workspaceStack.translatesAutoresizingMaskIntoConstraints = NO;
    workspaceStack.axis = UILayoutConstraintAxisVertical;
    workspaceStack.spacing = 12;
    [workspace addSubview:workspaceStack];

    UIView *coverage = [[UIView alloc] init];
    coverage.translatesAutoresizingMaskIntoConstraints = NO;
    coverage.backgroundColor = TDColor(0xECFDF3);
    coverage.layer.cornerRadius = 12;
    UILabel *coverageTitle = TDLabel(@"Collection coverage", 15, UIFontWeightBold, TDColor(0x067647));
    UILabel *coverageBody = TDLabel(@"Touch · Scroll · Swipe · Screen edge · Scale · Text input · Focus · Dialog · Screen switch · Orientation · Accelerometer · Gyroscope · Anomaly · Collect",
        13, UIFontWeightRegular, TDText());
    UIStackView *coverageStack = [[UIStackView alloc] initWithArrangedSubviews:@[coverageTitle, coverageBody]];
    coverageStack.translatesAutoresizingMaskIntoConstraints = NO;
    coverageStack.axis = UILayoutConstraintAxisVertical;
    coverageStack.spacing = 6;
    [coverage addSubview:coverageStack];

    self.runButton = TDButton(@"Run Full Performance Test", TDBlue(), UIColor.whiteColor);
    [self.runButton addTarget:self action:@selector(runSuite) forControlEvents:UIControlEventTouchUpInside];
    self.detailsButton = TDButton(@"View Detailed Results", UIColor.whiteColor, TDBlue());
    self.detailsButton.layer.borderWidth = 1;
    self.detailsButton.layer.borderColor = TDBlue().CGColor;
    self.detailsButton.enabled = NO;
    self.detailsButton.alpha = 0.5;
    [self.detailsButton addTarget:self action:@selector(showDetails) forControlEvents:UIControlEventTouchUpInside];

    self.edgeIndicator = [[UIView alloc] init];
    self.edgeIndicator.translatesAutoresizingMaskIntoConstraints = NO;
    self.edgeIndicator.backgroundColor = TDBlue();
    self.edgeIndicator.layer.cornerRadius = 3;
    self.edgeIndicator.alpha = 0;

    UIStackView *mainStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        title, subtitle, progressCard, metricRow1, metricRow2, workspace,
        coverage, self.runButton, self.detailsButton]];
    mainStack.translatesAutoresizingMaskIntoConstraints = NO;
    mainStack.axis = UILayoutConstraintAxisVertical;
    mainStack.spacing = 14;
    [content addSubview:mainStack];
    [self.view addSubview:header];
    [self.view addSubview:page];
    [self.view addSubview:self.edgeIndicator];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [header.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [header.heightAnchor constraintEqualToConstant:60],
        [self.backButton.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:12],
        [self.backButton.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [self.backButton.widthAnchor constraintEqualToConstant:80],
        [headerTitle.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-20],
        [headerTitle.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [page.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [page.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [page.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [page.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [content.topAnchor constraintEqualToAnchor:page.contentLayoutGuide.topAnchor],
        [content.leadingAnchor constraintEqualToAnchor:page.contentLayoutGuide.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:page.contentLayoutGuide.trailingAnchor],
        [content.bottomAnchor constraintEqualToAnchor:page.contentLayoutGuide.bottomAnchor],
        [content.widthAnchor constraintEqualToAnchor:page.frameLayoutGuide.widthAnchor],
        [mainStack.topAnchor constraintEqualToAnchor:content.topAnchor],
        [mainStack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [mainStack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [mainStack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-28],
        [progressStack.topAnchor constraintEqualToAnchor:progressCard.topAnchor constant:18],
        [progressStack.leadingAnchor constraintEqualToAnchor:progressCard.leadingAnchor constant:18],
        [progressStack.trailingAnchor constraintEqualToAnchor:progressCard.trailingAnchor constant:-18],
        [progressStack.bottomAnchor constraintEqualToAnchor:progressCard.bottomAnchor constant:-18],
        [workspaceStack.topAnchor constraintEqualToAnchor:workspace.topAnchor constant:18],
        [workspaceStack.leadingAnchor constraintEqualToAnchor:workspace.leadingAnchor constant:18],
        [workspaceStack.trailingAnchor constraintEqualToAnchor:workspace.trailingAnchor constant:-18],
        [workspaceStack.bottomAnchor constraintEqualToAnchor:workspace.bottomAnchor constant:-18],
        [self.feedScrollView.heightAnchor constraintEqualToConstant:180],
        [feed.topAnchor constraintEqualToAnchor:self.feedScrollView.contentLayoutGuide.topAnchor],
        [feed.leadingAnchor constraintEqualToAnchor:self.feedScrollView.contentLayoutGuide.leadingAnchor constant:12],
        [feed.trailingAnchor constraintEqualToAnchor:self.feedScrollView.contentLayoutGuide.trailingAnchor constant:-12],
        [feed.bottomAnchor constraintEqualToAnchor:self.feedScrollView.contentLayoutGuide.bottomAnchor],
        [feed.widthAnchor constraintEqualToAnchor:self.feedScrollView.frameLayoutGuide.widthAnchor constant:-24],
        [coverageStack.topAnchor constraintEqualToAnchor:coverage.topAnchor constant:16],
        [coverageStack.leadingAnchor constraintEqualToAnchor:coverage.leadingAnchor constant:16],
        [coverageStack.trailingAnchor constraintEqualToAnchor:coverage.trailingAnchor constant:-16],
        [coverageStack.bottomAnchor constraintEqualToAnchor:coverage.bottomAnchor constant:-16],
        [self.edgeIndicator.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.edgeIndicator.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [self.edgeIndicator.widthAnchor constraintEqualToConstant:6],
        [self.edgeIndicator.heightAnchor constraintEqualToConstant:100]
    ]];
}

- (void)touchTargetActivated {
    self.touchTarget.selected = !self.touchTarget.selected;
}

- (void)backTapped {
    if (self.running) return;
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)runSuite {
    if (self.running) return;
    self.running = YES;
    self.completedScenarios = 0;
    self.scenarios = [NSMutableArray array];
    self.latestResult = nil;
    self.collectCallMilliseconds = 0;
    self.accountField.text = @"";
    self.passwordField.text = @"";
    self.progressView.progress = 0;
    self.progressLabel.text = @"0 / 11 scenarios";
    self.cpuValue.text = self.memoryValue.text = self.framesValue.text = self.collectValue.text = @"—";
    self.runButton.enabled = NO;
    [self.runButton setTitle:@"Test in progress…" forState:UIControlStateNormal];
    self.detailsButton.enabled = NO;
    self.detailsButton.alpha = 0.5;
    self.backButton.enabled = NO;
    self.recorder = [[TDPerformanceRecorder alloc] init];
    [self.recorder startFrames];
    self.suiteWallStart = TDPerformanceWallMilliseconds();
    self.suiteCPUStart = TDPerformanceCPUMilliseconds();
    self.suiteMemoryStart = TDPerformanceMemoryKilobytes();
    [self updateStatus:@"1/11 · Sensors and idle workload"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"idle_and_sensors"];
    [self after:5.0 block:^{ [self finishScenario:snapshot next:^{ [self runTapScenario]; }]; }];
}

- (void)runTapScenario {
    [self updateStatus:@"2/11 · Human-paced touch events"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"tap_16_human"];
    [self repeatTap:0 completion:^{ [self finishScenario:snapshot next:^{ [self runScrollScenario]; }]; }];
}

- (void)repeatTap:(NSInteger)index completion:(void (^)(void))completion {
    if (!self.running) return;
    if (index >= 16) { completion(); return; }
    [self.touchTarget sendActionsForControlEvents:UIControlEventTouchDown];
    NSTimeInterval press = ((double[]){0.072, 0.096, 0.084, 0.118})[index % 4];
    [self after:press block:^{
        [self.touchTarget sendActionsForControlEvents:UIControlEventTouchUpInside];
        NSTimeInterval think = ((double[]){0.360, 0.520, 0.410, 0.680, 0.455})[index % 5];
        [self after:think block:^{ [self repeatTap:index + 1 completion:completion]; }];
    }];
}

- (void)runScrollScenario {
    [self updateStatus:@"3/11 · Scroll and swipe gestures"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"scroll_swipe_6_human"];
    [self repeatScroll:0 completion:^{ [self finishScenario:snapshot next:^{ [self runEdgeScenario]; }]; }];
}

- (void)repeatScroll:(NSInteger)index completion:(void (^)(void))completion {
    if (!self.running) return;
    if (index >= 6) { completion(); return; }
    CGFloat maximum = MAX(0, self.feedScrollView.contentSize.height - self.feedScrollView.bounds.size.height);
    CGFloat target = index % 2 == 0 ? MIN(maximum, self.feedScrollView.contentOffset.y + 520) :
        MAX(0, self.feedScrollView.contentOffset.y - 420);
    [UIView animateWithDuration:0.30 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.feedScrollView.contentOffset = CGPointMake(0, target);
    } completion:^(BOOL finished) {
        [self after:0.65 block:^{ [self repeatScroll:index + 1 completion:completion]; }];
    }];
}

- (void)runEdgeScenario {
    [self updateStatus:@"4/11 · Screen-edge pan gestures"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"screen_edge_pan_3_human"];
    [self repeatEdge:0 completion:^{ [self finishScenario:snapshot next:^{ [self runScaleScenario]; }]; }];
}

- (void)repeatEdge:(NSInteger)index completion:(void (^)(void))completion {
    if (!self.running) return;
    if (index >= 3) { completion(); return; }
    self.edgeIndicator.alpha = 1;
    self.edgeIndicator.transform = CGAffineTransformIdentity;
    [UIView animateWithDuration:0.32 animations:^{
        self.edgeIndicator.transform = CGAffineTransformMakeTranslation(self.view.bounds.size.width * 0.72, 0);
    } completion:^(BOOL finished) {
        self.edgeIndicator.alpha = 0;
        [self after:0.85 block:^{ [self repeatEdge:index + 1 completion:completion]; }];
    }];
}

- (void)runScaleScenario {
    [self updateStatus:@"5/11 · Multi-touch scale gestures"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"pinch_scale_3_human"];
    [self repeatScale:0 completion:^{ [self finishScenario:snapshot next:^{ [self runInputScenario]; }]; }];
}

- (void)repeatScale:(NSInteger)index completion:(void (^)(void))completion {
    if (!self.running) return;
    if (index >= 3) { completion(); return; }
    [UIView animateWithDuration:0.26 animations:^{
        self.touchTarget.transform = CGAffineTransformMakeScale(1.08, 1.08);
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.20 animations:^{ self.touchTarget.transform = CGAffineTransformIdentity; }
            completion:^(BOOL finished2) {
            [self after:0.85 block:^{ [self repeatScale:index + 1 completion:completion]; }];
        }];
    }];
}

- (void)runInputScenario {
    [self updateStatus:@"6/11 · Rhythm text input"];
    [self.accountField becomeFirstResponder];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"text_input_32_human"];
    NSString *text = @"TrustDecisionBehaviorPerformance2026";
    NSArray<NSNumber *> *delays = @[@0.145, @0.190, @0.125, @0.230, @0.165, @0.280];
    [self repeatAction:0 count:32 delays:delays action:^(NSInteger index) {
        NSString *character = [text substringWithRange:NSMakeRange(index % text.length, 1)];
        [self.accountField insertText:character];
    } completion:^{ [self finishScenario:snapshot next:^{ [self runFocusScenario]; }]; }];
}

- (void)runFocusScenario {
    [self updateStatus:@"7/11 · Input focus switching"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"focus_switch_6_human"];
    [self repeatAction:0 count:6 delays:@[@0.520, @0.780, @0.640] action:^(NSInteger index) {
        [(index % 2 == 0 ? self.accountField : self.passwordField) becomeFirstResponder];
    } completion:^{
        [self.view endEditing:YES];
        [self finishScenario:snapshot next:^{ [self runDialogScenario]; }];
    }];
}

- (void)runDialogScenario {
    [self updateStatus:@"8/11 · Dialog lifecycle"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"dialog_3_human"];
    [self repeatDialog:3 completion:^{ [self finishScenario:snapshot next:^{ [self runNavigationScenario]; }]; }];
}

- (void)repeatDialog:(NSInteger)remaining completion:(void (^)(void))completion {
    if (!self.running) return;
    if (remaining <= 0) { completion(); return; }
    UIAlertController *dialog = [UIAlertController alertControllerWithTitle:@"Account security review"
        message:@"Verifying this session and its interaction pattern."
        preferredStyle:UIAlertControllerStyleAlert];
    [dialog addAction:[UIAlertAction actionWithTitle:@"Confirm" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:dialog animated:NO completion:^{
        [self after:0.65 block:^{
            [dialog dismissViewControllerAnimated:NO completion:^{
                [self after:0.50 block:^{ [self repeatDialog:remaining - 1 completion:completion]; }];
            }];
        }];
    }];
}

- (void)runNavigationScenario {
    [self updateStatus:@"9/11 · Screen navigation"];
    self.navigationSnapshot = [self.recorder begin:@"screen_switch_4_human"];
    self.navigationRemaining = 4;
    [self launchDetail];
}

- (void)launchDetail {
    if (!self.running) return;
    TDPerformanceDetailViewController *detail = [[TDPerformanceDetailViewController alloc] init];
    __weak typeof(self) weakSelf = self;
    detail.completion = ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self.running) return;
        self.navigationRemaining--;
        if (self.navigationRemaining > 0) {
            [self after:0.55 block:^{ [self launchDetail]; }];
        } else {
            [self finishScenario:self.navigationSnapshot next:^{ [self runOrientationScenario]; }];
        }
    };
    [self.navigationController pushViewController:detail animated:YES];
}

- (void)runOrientationScenario {
    [self updateStatus:@"10/11 · Orientation changes"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"orientation_switch_2_human"];
    [self requestLandscape:YES completion:^{
        [self requestLandscape:NO completion:^{
            [self finishScenario:snapshot next:^{ [self runCollectScenario]; }];
        }];
    }];
}

- (void)requestLandscape:(BOOL)landscape completion:(void (^)(void))completion {
    UIInterfaceOrientationMask mask = landscape ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskPortrait;
    self.testOrientationMask = mask;
    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        UIWindowSceneGeometryPreferencesIOS *preferences =
            [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
        [self.view.window.windowScene requestGeometryUpdateWithPreferences:preferences errorHandler:^(NSError *error) {
            NSLog(@"[PerformanceLab] Orientation request failed: %@", error.localizedDescription);
        }];
    } else {
        // Test-demo compatibility for iOS 13–15, where UIKit has no public scene-geometry API.
        NSNumber *orientation = @(landscape ? UIDeviceOrientationLandscapeRight : UIDeviceOrientationPortrait);
        [UIDevice.currentDevice setValue:orientation forKey:@"orientation"];
        [UIViewController attemptRotationToDeviceOrientation];
    }
    [self after:1.2 block:completion];
}

- (void)runCollectScenario {
    [self updateStatus:@"11/11 · Metric processing and encryption"];
    TDPerformanceSnapshot *snapshot = [self.recorder begin:@"collect_sync"];
    uint64_t start = TDPerformanceWallMilliseconds();
#if TD_BEHAVIOR_BENCHMARK_BASELINE
    NSInteger collectCode = 0;
#else
    TDBehaviorResultStruct result = [TDBehavior collect];
    NSInteger collectCode = result.code;
#endif
    self.collectCallMilliseconds = TDPerformanceWallMilliseconds() - start;
    [self after:0.6 block:^{
        NSMutableDictionary *scenario = [[self.recorder end:snapshot] mutableCopy];
        scenario[@"call_ms"] = @(self.collectCallMilliseconds);
        scenario[@"code"] = @(collectCode);
        [self.scenarios addObject:scenario];
        [self markComplete];
        [self finishSuite];
    }];
}

- (void)finishScenario:(TDPerformanceSnapshot *)snapshot next:(void (^)(void))next {
    if (!self.running || self.navigationController.topViewController != self) return;
    [self.scenarios addObject:[self.recorder end:snapshot]];
    [self markComplete];
    [self after:0.12 block:next];
}

- (void)markComplete {
    self.completedScenarios++;
    self.progressView.progress = self.completedScenarios / (float)TDPerformanceScenarioCount;
    self.progressLabel.text = [NSString stringWithFormat:@"%ld / %ld scenarios",
        (long)self.completedScenarios, (long)TDPerformanceScenarioCount];
}

- (void)finishSuite {
    [self.recorder stopFrames];
    uint64_t memoryEnd = TDPerformanceMemoryKilobytes();
    NSDictionary *overall = [self.recorder overall];
    UIDevice *device = UIDevice.currentDevice;
    NSString *sdkVersion = @"not integrated";
#if !TD_BEHAVIOR_BENCHMARK_BASELINE
    sdkVersion = [TDBehavior sdkVersion] ?: @"unknown";
#endif
    NSMutableDictionary *result = [@{
        @"sdk_enabled": @(!TD_BEHAVIOR_BENCHMARK_BASELINE),
        @"sdk_version": sdkVersion,
        @"suite_wall_ms": @(TDPerformanceWallMilliseconds() - self.suiteWallStart),
        @"suite_cpu_ms": @(TDPerformanceCPUMilliseconds() - self.suiteCPUStart),
        @"memory_start_kb": @(self.suiteMemoryStart),
        @"memory_end_kb": @(memoryEnd),
        @"memory_delta_kb": @((int64_t)memoryEnd - (int64_t)self.suiteMemoryStart),
        @"device": TDPerformanceMachineName(),
        @"ios": device.systemVersion ?: @"unknown",
        @"overall": overall,
        @"scenarios": self.scenarios
    } mutableCopy];
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil];
    NSURL *directory = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
        inDomains:NSUserDomainMask].firstObject;
    [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    [json writeToURL:[directory URLByAppendingPathComponent:@"performance_result.json"] atomically:YES];
    NSData *compactJSON = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
    NSString *compactText = [[NSString alloc] initWithData:compactJSON encoding:NSUTF8StringEncoding];
    NSLog(@"TD_PERFORMANCE_RESULT:%@", compactText ?: @"{}");
    self.latestResult = result;
    self.cpuValue.text = [NSString stringWithFormat:@"%@ ms", result[@"suite_cpu_ms"]];
    self.memoryValue.text = [NSString stringWithFormat:@"%+.2f MB",
        [result[@"memory_delta_kb"] doubleValue] / 1024.0];
    self.framesValue.text = [NSString stringWithFormat:@"%@ frames", overall[@"jank_32ms"]];
    self.collectValue.text = [NSString stringWithFormat:@"%llu ms", self.collectCallMilliseconds];
    [self updateStatus:@"Completed · all performance scenarios exercised"];
    self.detailsButton.enabled = YES;
    self.detailsButton.alpha = 1;
    self.runButton.enabled = YES;
    [self.runButton setTitle:@"Run Again" forState:UIControlStateNormal];
    self.backButton.enabled = YES;
    self.running = NO;
    if ([NSProcessInfo.processInfo.environment[@"TD_AUTORUN_PERFORMANCE_EXIT"] isEqualToString:@"1"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ exit(0); });
    }
}

- (void)showDetails {
    if (!self.latestResult) return;
    NSData *json = [NSJSONSerialization dataWithJSONObject:self.latestResult options:NSJSONWritingPrettyPrinted error:nil];
    NSString *text = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] ?: self.latestResult.description;
    [self presentResultWithTitle:@"Performance Test Result" content:text actionTitle:@"Done" completion:nil];
}

- (void)updateStatus:(NSString *)status { self.statusLabel.text = status; }

- (void)repeatAction:(NSInteger)index count:(NSInteger)count delays:(NSArray<NSNumber *> *)delays
              action:(void (^)(NSInteger index))action completion:(void (^)(void))completion {
    if (!self.running) return;
    if (index >= count) { completion(); return; }
    action(index);
    [self after:delays[index % delays.count].doubleValue block:^{
        [self repeatAction:index + 1 count:count delays:delays action:action completion:completion];
    }];
}

- (void)after:(NSTimeInterval)delay block:(void (^)(void))block {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{ if (self.running) block(); });
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isMovingFromParentViewController || self.navigationController == nil) {
        self.running = NO;
        [self.recorder stopFrames];
    }
}

@end
