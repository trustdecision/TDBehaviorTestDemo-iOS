#import "TDFaceReadyViewController.h"
#import "DemoConfig.h"
#import "DemoSupport.h"
#import <TDMobRisk/TDMobRisk.h>
#import "VideoOutputHook.h"

static NSUInteger showLivenessCount = 0;

static NSString *TDLivenessResultText(NSDictionary *resultDictionary) {
    if (![resultDictionary isKindOfClass:NSDictionary.class]) return @"{}";
    if (![NSJSONSerialization isValidJSONObject:resultDictionary]) return resultDictionary.description;
    NSData *data = [NSJSONSerialization dataWithJSONObject:resultDictionary
        options:NSJSONWritingPrettyPrinted error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        : resultDictionary.description;
}

@interface TDFaceReadyViewController ()
@property (nonatomic, strong) UIButton *startButton;
@property (nonatomic, copy) NSString *livenessLicense;
@property (nonatomic, assign) BOOL loading;
@end

@implementation TDFaceReadyViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    [self buildUI];
}

- (void)buildUI {
    self.view.backgroundColor = UIColor.whiteColor;
    [self.navigationItem setHidesBackButton:YES animated:YES];

    UIButton *closeButton = [[UIButton alloc] init];
    closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    [closeButton addTarget:self action:@selector(closeButtonClick:)
        forControlEvents:UIControlEventTouchUpInside];
    [closeButton setImage:[UIImage imageNamed:@"close"] forState:UIControlStateNormal];
    [closeButton setImage:[UIImage imageNamed:@"close"] forState:UIControlStateSelected];
    closeButton.accessibilityLabel = @"Close face recognition";
    [self.view addSubview:closeButton];
    [NSLayoutConstraint activateConstraints:@[
        [closeButton.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:20],
        [closeButton.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20],
        [closeButton.widthAnchor constraintEqualToConstant:44],
        [closeButton.heightAnchor constraintEqualToConstant:44]
    ]];

    UIFont *font12 = [UIFont fontWithName:@"PingFang SC" size:12.0]
        ?: [UIFont systemFontOfSize:12.0];
    UIFont *font16 = [UIFont fontWithName:@"PingFang SC" size:16.0]
        ?: [UIFont systemFontOfSize:16.0];
    UIFont *font20 = [UIFont fontWithName:@"PingFang SC" size:20.0]
        ?: [UIFont systemFontOfSize:20.0];
    UIFont *font32 = [UIFont fontWithName:@"PingFang SC" size:32.0]
        ?: [UIFont systemFontOfSize:32.0];
    UIColor *lightBlue = TDColor(0x828292);

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.text = @"Selfie Time！";
    titleLabel.font = font32;
    titleLabel.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:titleLabel];

    CGFloat ratio = CGRectGetHeight(UIScreen.mainScreen.bounds) / 891.0;
    [NSLayoutConstraint activateConstraints:@[
        [titleLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor constant:15],
        [titleLabel.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:162 * ratio]
    ]];

    UILabel *readyLabel = [[UILabel alloc] init];
    readyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    readyLabel.text = @"ready";
    readyLabel.font = font16;
    [self.view addSubview:readyLabel];
    [NSLayoutConstraint activateConstraints:@[
        [readyLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [readyLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:6]
    ]];

    NSArray<NSDictionary<NSString *, NSString *> *> *tips = @[
        @{@"image": @"ocr_tip1", @"title": @"Good lighting"},
        @{@"image": @"ocr_tip2", @"title": @"No accessories: glasses, mask, hat, etc"},
        @{@"image": @"ocr_tip3", @"title": @"Camera at eye level"}
    ];
    __block UIView *topView = readyLabel;
    __block CGFloat imageTop = 59 * ratio;
    for (NSDictionary<NSString *, NSString *> *tip in tips) {
        UIImageView *imageView = [[UIImageView alloc] initWithImage:[UIImage imageNamed:tip[@"image"]]];
        imageView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:imageView];
        [NSLayoutConstraint activateConstraints:@[
            [imageView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:60],
            [imageView.topAnchor constraintEqualToAnchor:topView.bottomAnchor constant:imageTop],
            [imageView.widthAnchor constraintEqualToConstant:48],
            [imageView.heightAnchor constraintEqualToConstant:48]
        ]];

        UILabel *label = [[UILabel alloc] init];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.font = font20;
        label.textColor = lightBlue;
        label.text = tip[@"title"];
        label.numberOfLines = 0;
        [self.view addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:imageView.trailingAnchor constant:10],
            [label.centerYAnchor constraintEqualToAnchor:imageView.centerYAnchor],
            [label.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-30]
        ]];
        topView = imageView;
        imageTop = 24;
    }

    self.startButton = [[UIButton alloc] init];
    self.startButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.startButton addTarget:self action:@selector(startRecordingButtonClick:)
        forControlEvents:UIControlEventTouchUpInside];
    [self.startButton setTitle:@"Start" forState:UIControlStateNormal];
    [self.startButton setTitle:@"Start" forState:UIControlStateSelected];
    [self.startButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [self.startButton setTitleColor:UIColor.whiteColor forState:UIControlStateSelected];
    self.startButton.backgroundColor = TDColor(0x12B455);
    self.startButton.layer.cornerRadius = 22;
    self.startButton.layer.masksToBounds = YES;
    [self.view addSubview:self.startButton];
    [NSLayoutConstraint activateConstraints:@[
        [self.startButton.topAnchor constraintEqualToAnchor:topView.topAnchor constant:101 * ratio],
        [self.startButton.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:46],
        [self.startButton.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-46],
        [self.startButton.heightAnchor constraintEqualToConstant:44]
    ]];

    UIButton *replayAttackButton = [[UIButton alloc] init];
    replayAttackButton.translatesAutoresizingMaskIntoConstraints = NO;
    [replayAttackButton addTarget:self action:@selector(replayAttackTestButtonClick:)
        forControlEvents:UIControlEventTouchUpInside];
    [replayAttackButton setTitle:@"Replay Attack Test" forState:UIControlStateNormal];
    [replayAttackButton setTitleColor:TDColor(0xD92D20) forState:UIControlStateNormal];
    replayAttackButton.titleLabel.font = font16;
    replayAttackButton.backgroundColor = UIColor.whiteColor;
    replayAttackButton.layer.borderColor = TDColor(0xD92D20).CGColor;
    replayAttackButton.layer.borderWidth = 1.0;
    replayAttackButton.layer.cornerRadius = 22;
    replayAttackButton.layer.masksToBounds = YES;
    [self.view addSubview:replayAttackButton];
    [NSLayoutConstraint activateConstraints:@[
        [replayAttackButton.topAnchor constraintEqualToAnchor:self.startButton.bottomAnchor constant:12],
        [replayAttackButton.leadingAnchor constraintEqualToAnchor:self.startButton.leadingAnchor],
        [replayAttackButton.trailingAnchor constraintEqualToAnchor:self.startButton.trailingAnchor],
        [replayAttackButton.heightAnchor constraintEqualToConstant:44]
    ]];

    UILabel *poweredLabel = [[UILabel alloc] init];
    poweredLabel.translatesAutoresizingMaskIntoConstraints = NO;
    poweredLabel.text = @"Powered by TrustDecision";
    poweredLabel.textColor = lightBlue;
    poweredLabel.font = font12;
    [self.view addSubview:poweredLabel];
    [NSLayoutConstraint activateConstraints:@[
        [poweredLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [poweredLabel.topAnchor constraintEqualToAnchor:replayAttackButton.bottomAnchor constant:12]
    ]];
}

- (void)closeButtonClick:(UIButton *)button {
    button.enabled = NO;
    if (self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    } else {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)replayAttackTestButtonClick:(UIButton *)button {
    
    [VideoOutputHook startHook];
    
    [self startRecordingButtonClick:nil];
}

- (void)getLicenseWithCompletion:(void (^)(NSString * _Nullable, NSError * _Nullable))completion {
    NSString *country = COUNTRY.lowercaseString;
    if ([country isEqualToString:@"idna"]) country = @"id";
    if (![country isEqualToString:@"sg"] && ![country isEqualToString:@"id"]) country = @"sg";

    NSURLComponents *components = [NSURLComponents componentsWithString:
        [NSString stringWithFormat:@"https://%@-credit.apitd.net/verification/kyc/sdk/liveness/license/v1", country]];
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"partner_code" value:PARTNER],
        [NSURLQueryItem queryItemWithName:@"partner_key" value:PARTNER_KEY]
    ];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = HTTP_TIMEOUT_SECONDS;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"session_duration" : @"86400"}
        options:0 error:nil];

    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:
        ^(NSData *data, NSURLResponse *response, NSError *requestError) {
        NSError *error = requestError;
        NSString *license = nil;
        if (!error) {
            NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
            if (![httpResponse isKindOfClass:NSHTTPURLResponse.class]
                || httpResponse.statusCode < 200 || httpResponse.statusCode >= 300) {
                error = [NSError errorWithDomain:@"TDBehaviorTestDemo.Liveness"
                    code:httpResponse.statusCode
                    userInfo:@{NSLocalizedDescriptionKey : @"Failed to obtain the liveness license."}];
            }
        }
        if (!error) {
            id result = data.length > 0
                ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
            if ([result isKindOfClass:NSDictionary.class]) {
                id value = ((NSDictionary *)result)[@"license"];
                if ([value isKindOfClass:NSString.class]) license = value;
            }
            if (license.length == 0 && !error) {
                error = [NSError errorWithDomain:@"TDBehaviorTestDemo.Liveness" code:-1
                    userInfo:@{NSLocalizedDescriptionKey : @"The liveness server returned an empty license."}];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(license, error);
        });
    }] resume];
}

- (void)showLivenessWithLicense:(NSString *)license {
    TDMobRiskManager_t *manager = [TDMobRiskManager sharedManager];
    TDLivenessShowStyle showStyle = showLivenessCount % 2 == 0
        ? TDLivenessShowStylePush : TDLivenessShowStylePresent;
    __weak typeof(self) weakSelf = self;
    manager->showLivenessWithShowStyle(self, license, showStyle,
        ^(NSDictionary *resultDictionary) {
            NSLog(@"[TDBehaviorTestDemo] Liveness success: %@", resultDictionary);
            [weakSelf finishLivenessAndShowResult:resultDictionary success:YES];
        }, ^(NSDictionary *resultDictionary) {
            NSLog(@"[TDBehaviorTestDemo] Liveness failed: %@", resultDictionary);
            [weakSelf finishLivenessAndShowResult:resultDictionary success:NO];
        });
    showLivenessCount++;
}

- (void)finishLivenessAndShowResult:(NSDictionary *)resultDictionary success:(BOOL)success {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self finishLiveness];
        // 活体页面可能正在执行退出动画，稍后再展示识别结果，避免两个
        // ViewController 同时 present 导致结果弹窗无法显示。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
            if (!self.viewIfLoaded.window) return;
            NSString *resultTitle = success
                ? @"Face verification successful" : @"Face verification failed";
            NSString *riskTitle = success
                ? @"Face verification successful · Risk result"
                : @"Face verification failed · Risk result";
            __weak typeof(self) weakSelf = self;
            [self presentResultWithTitle:resultTitle
                content:TDLivenessResultText(resultDictionary)
                actionTitle:@"Confirm"
                completion:^{
                    __strong typeof(weakSelf) self = weakSelf;
                    if (self.viewIfLoaded.window) [self submitRiskWithTitle:riskTitle];
                }];
        });
    });
}

- (void)finishLiveness {
    [VideoOutputHook stopHook];
    self.loading = NO;
    self.startButton.enabled = YES;
    [self.startButton setTitle:@"Start" forState:UIControlStateNormal];
}

- (void)startRecordingButtonClick:(UIButton *)button {
    if (self.loading) return;
    self.loading = YES;
    button.enabled = NO;
    [button setTitle:@"Preparing…" forState:UIControlStateNormal];

    if (self.livenessLicense.length > 0) {
        [self showLivenessWithLicense:self.livenessLicense];
        return;
    }

    __weak typeof(self) weakSelf = self;
    [self getLicenseWithCompletion:^(NSString *license, NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (error || license.length == 0) {
            [self finishLiveness];
            TDShowMessage(self, error.localizedDescription ?: @"Failed to obtain the liveness license.");
            return;
        }
        self.livenessLicense = license;
        if (self.viewIfLoaded.window) [self showLivenessWithLicense:license];
        else [self finishLiveness];
    }];
}

@end
