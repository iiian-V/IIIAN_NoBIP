// NoBIP — 카메라 동영상 녹화음 + 화면 기록음 제거 (iPhone 14 Pro / iOS 16.1.2 / RootHide 실측 기준)
//
// [Camera] CameraUI는 지역 판정 없이 항상 효과음을 요청한다.
//   시작: -[CUCaptureController _internalStartCapturingVideoWithRequest:error:]
//         → AudioServicesPlaySystemSoundWithCompletion(1117, block)
//         block → _didPlayBeginVideoRecordingSound → (main) _processPendingVideoCaptureRequest:  ← 실제 녹화 시작
//   정지: -[CUCaptureController videoRequestDidStopCapturing:] 블록 → AudioServicesPlaySystemSound(1118)
//   두 공개 함수는 명령어 3개짜리 점프 함수라 인라인 훅 금지(뒤 함수 침범 위험).
//   둘 다 AudioServicesPlaySystemSoundWithOptions(id, options, completion)로 모이므로 여기 한 곳만 후킹한다.
//   1117/1118이면 재생하지 않고, completion은 반드시 메인 큐에서 대신 실행한다(안 부르면 녹화가 시작되지 않음).
//
// [replayd] -[RPSession checkAndPlaySystemSessionSound:] 등은
//   if (+[RPHardwareUtility supportsShutterSound] || +isVoiceOverRunning) AudioServicesPlaySystemSound(1117/1118)
//   supportsShutterSound = MGCopyAnswer("RegionalBehaviorShutterClick") 그대로 → NO를 돌려주면 소리 경로 자체를 타지 않는다.

#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <string.h>
#import <os/log.h>

#define NB_SOUND_BEGIN_RECORD 1117
#define NB_SOUND_END_RECORD   1118
#define NB_STATUS_PATH "/var/mobile/Library/Logs/NoBIP_status.log"

static NSString *gProc = @"?";

// 진단: os_log(항상) + 단일 status 파일(샌드박스가 막으면 실패 원인을 os_log에 남김)
static void NBStatus(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void NBStatus(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);

    NSString *line = [NSString stringWithFormat:@"%.3f [%@ pid=%d] %@\n",
                      [[NSDate date] timeIntervalSince1970], gProc, getpid(), body];
    os_log(OS_LOG_DEFAULT, "[NoBIP] %{public}s", line.UTF8String);

    int fd = open(NB_STATUS_PATH, O_WRONLY | O_APPEND | O_CREAT, 0644);
    if (fd < 0) {
        os_log(OS_LOG_DEFAULT, "[NoBIP] status 파일 열기 실패 errno=%d (%{public}s)", errno, strerror(errno));
        return;
    }
    const char *s = line.UTF8String;
    write(fd, s, strlen(s));
    close(fd);
}

#pragma mark - Camera

typedef void (^NBCompletion)(void);
static void (*orig_PlayWithOptions)(SystemSoundID, CFDictionaryRef, NBCompletion);

static void hook_PlayWithOptions(SystemSoundID sid, CFDictionaryRef options, NBCompletion completion) {
    if (sid == NB_SOUND_BEGIN_RECORD || sid == NB_SOUND_END_RECORD) {
        NBStatus(@"차단 soundID=%u options=%s completion=%s",
                 (unsigned)sid, options ? "있음" : "NULL", completion ? "있음" : "NULL");
        if (completion) {
            NBCompletion c = [completion copy];
            dispatch_async(dispatch_get_main_queue(), ^{ c(); });
        }
        return;
    }
    orig_PlayWithOptions(sid, options, completion);
}

static void NBInitCamera(void) {
    void *sym = dlsym(RTLD_DEFAULT, "AudioServicesPlaySystemSoundWithOptions");
    if (!sym) {
        NBStatus(@"Camera 훅 실패: AudioServicesPlaySystemSoundWithOptions 심볼 없음 (%s)", dlerror() ?: "dlerror 없음");
        return;
    }
    MSHookFunction(sym, (void *)hook_PlayWithOptions, (void **)&orig_PlayWithOptions);
    NBStatus(@"Camera 훅 설치: AudioServicesPlaySystemSoundWithOptions=%p orig=%p", sym, orig_PlayWithOptions);
}

#pragma mark - replayd

%group ReplayD
%hook RPHardwareUtility
+ (BOOL)supportsShutterSound {
    BOOL original = %orig;
    NBStatus(@"supportsShutterSound 원래값=%d → 0", original);
    return NO;
}
%end
%end

static void NBInitReplayd(void) {
    Class cls = objc_getClass("RPHardwareUtility");
    if (!cls) {
        NBStatus(@"replayd 훅 실패: RPHardwareUtility 클래스 없음");
        return;
    }
    if (![cls respondsToSelector:@selector(supportsShutterSound)]) {
        NBStatus(@"replayd 훅 실패: +supportsShutterSound 없음");
        return;
    }
    %init(ReplayD);
    NBStatus(@"replayd 훅 설치: +[RPHardwareUtility supportsShutterSound]");
}

%ctor {
    @autoreleasepool {
        gProc = [NSProcessInfo processInfo].processName ?: @"?";
        if ([gProc isEqualToString:@"Camera"]) {
            NBInitCamera();
        } else if ([gProc isEqualToString:@"replayd"]) {
            NBInitReplayd();
        } else {
            NBStatus(@"대상 아님, 훅 미설치");
        }
    }
}
