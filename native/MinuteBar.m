#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <UserNotifications/UserNotifications.h>
#import "engine.h"

static const CGFloat PanelWidth = 354;
static const CGFloat PanelHeight = 450;
static NSString *const TaskDrag = @"app.minutebar.task-row";
static NSString *const ShortcutNames[] = {@"Off", @"⌃⇧Space", @"⌃⌥Space", @"⌃⇧X", @"⌃⌥X"};

@interface TopView : NSView
@end
@implementation TopView
- (BOOL)isFlipped { return YES; }
@end

@interface TaskTable : NSTableView
@property(nonatomic, copy) void (^deleteSelection)(void);
@property(nonatomic, copy) void (^moveSelection)(NSInteger offset);
@end
@implementation TaskTable
- (void)keyDown:(NSEvent *)event {
    NSEventModifierFlags modifiers = event.modifierFlags &
        (NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift | NSEventModifierFlagCommand);
    if ((event.keyCode == 51 || event.keyCode == 117) && self.selectedRow >= 0 && self.deleteSelection) {
        self.deleteSelection();
    } else if ((event.keyCode == 125 || event.keyCode == 126) && self.selectedRow >= 0 && self.moveSelection &&
               modifiers == NSEventModifierFlagOption) {
        self.moveSelection(event.keyCode == 125 ? 1 : -1);
    } else {
        [super keyDown:event];
    }
}
@end

@interface MinuteBar : NSObject <NSApplicationDelegate, NSPopoverDelegate, NSTableViewDataSource, NSTableViewDelegate, UNUserNotificationCenterDelegate> {
    Engine *_engine;
    NSStatusItem *_status;
    NSPopover *_popover;
    NSSegmentedControl *_tabs;
    NSArray<NSView *> *_pages;
    NSButton *_settings;
    NSTextField *_notice;
    NSTextField *_taskEntry;
    TaskTable *_taskTable;
    NSTextField *_taskEmpty;
    NSTextField *_taskCount;
    NSTextField *_duration;
    NSTextField *_timerDisplay;
    NSTextField *_timerState;
    NSButton *_timerButton;
    NSButton *_timerReset;
    NSTextField *_watchDisplay;
    NSButton *_watchButton;
    NSButton *_lapButton;
    NSButton *_watchReset;
    NSTableView *_lapTable;
    NSTextField *_lapEmpty;
    NSArray<NSDictionary *> *_tasks;
    NSArray<NSNumber *> *_laps;
    MBClockView _clock;
    NSString *_message;
    BOOL _statusShowsTimer;
    BOOL _statusShowsFinished;
    NSTimer *_tick;
    NSDate *_retryAt;
    EventHotKeyRef _hotkey;
    EventHandlerRef _hotkeyHandler;
    BOOL _smoke;
    NSURL *_dataDirectory;
}
- (instancetype)initWithSmoke:(BOOL)smoke;
- (void)togglePopover:(id)sender;
- (BOOL)runSmoke;
@end

static id ReadJSON(char *json) {
    NSData *data = [NSData dataWithBytes:json length:strlen(json)];
    mb_free(json);
    return [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil];
}

static NSTextField *Label(NSString *value, CGFloat size, NSFontWeight weight, NSColor *color, NSRect frame) {
    NSTextField *label = [NSTextField labelWithString:value];
    label.font = [NSFont systemFontOfSize:size weight:weight];
    label.textColor = color;
    label.frame = frame;
    return label;
}

static NSButton *TextButton(NSString *title, id target, SEL action, NSRect frame) {
    NSButton *button = [NSButton buttonWithTitle:title target:target action:action];
    button.frame = frame;
    return button;
}

static NSButton *IconButton(NSString *symbol, NSString *name, id target, SEL action, NSRect frame) {
    NSButton *button = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:name]
                                         target:target action:action];
    button.frame = frame;
    button.bordered = NO;
    button.toolTip = name;
    [button setAccessibilityLabel:name];
    return button;
}

static NSTextField *ClockLabel(NSRect frame) {
    NSTextField *label = Label(@"00:00", 44, NSFontWeightSemibold, NSColor.labelColor, frame);
    label.font = [NSFont monospacedDigitSystemFontOfSize:44 weight:NSFontWeightSemibold];
    label.alignment = NSTextAlignmentCenter;
    return label;
}

static void AddSeparator(NSView *host, CGFloat y) {
    NSBox *separator = [[NSBox alloc] initWithFrame:NSMakeRect(18, y, PanelWidth - 36, 1)];
    separator.boxType = NSBoxSeparator;
    [host addSubview:separator];
}

static NSString *ClockText(uint64_t ms, BOOL countdown, BOOL fractional) {
    uint64_t seconds = ms / 1000 + (countdown && ms % 1000 != 0);
    unsigned long long hours = seconds / 3600, minutes = seconds / 60 % 60, rest = seconds % 60;
    NSString *whole = hours ? [NSString stringWithFormat:@"%llu:%02llu:%02llu", hours, minutes, rest]
                           : [NSString stringWithFormat:@"%02llu:%02llu", minutes, rest];
    return fractional ? [whole stringByAppendingFormat:@".%llu", (unsigned long long)(ms / 100 % 10)] : whole;
}

static uint64_t ParseDuration(NSString *input) {
    NSArray<NSString *> *parts = [[input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
                                  componentsSeparatedByString:@":"];
    if (parts.count > 3) return 0;
    uint64_t duration = 0;
    NSCharacterSet *notDigits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    for (NSUInteger i = 0; i < parts.count; i++) {
        NSString *part = parts[i];
        if (!part.length || part.length > 4 || [part rangeOfCharacterFromSet:notDigits].location != NSNotFound) return 0;
        NSUInteger number = part.integerValue;
        if (i && number >= 60) return 0;
        duration = duration * 60 + number;
    }
    if (parts.count == 1) duration *= 60;
    return duration <= 86399 ? duration : 0;
}

static OSStatus HotkeyEvent(__unused EventHandlerCallRef next, EventRef event, void *context) {
    EventHotKeyID identifier;
    OSStatus status = GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                                        sizeof(identifier), NULL, &identifier);
    if (status != noErr || identifier.signature != 'MnBr' || identifier.id != 1) return eventNotHandledErr;
    [(__bridge MinuteBar *)context togglePopover:nil];
    return noErr;
}

@implementation MinuteBar
- (instancetype)initWithSmoke:(BOOL)smoke {
    self = [super init];
    if (self) _smoke = smoke;
    return self;
}

- (BOOL)openEngineAt:(NSURL *)directory {
    char *error = NULL;
    _engine = mb_open(directory.fileSystemRepresentation, &error);
    if (_engine) return YES;
    NSString *message = ReadJSON(error);
    if (_smoke) {
        fprintf(stderr, "Open engine: %s\n", message.UTF8String);
    } else {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"MinuteBar couldn’t open its data";
        alert.informativeText = [NSString stringWithFormat:@"%@\n\n%@", message, directory.path];
        [alert runModal];
    }
    return NO;
}

- (void)applicationDidFinishLaunching:(__unused NSNotification *)notification {
    if (_smoke) {
        _dataDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    } else {
        NSURL *support = [[[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory
                                                                inDomains:NSUserDomainMask] firstObject];
        _dataDirectory = [support URLByAppendingPathComponent:@"MinuteBar" isDirectory:YES];
    }
    if (![self openEngineAt:_dataDirectory]) {
        if (_smoke) exit(EXIT_FAILURE);
        [NSApp terminate:nil];
        return;
    }
    [self buildStatusItem];
    _clock = mb_clocks(_engine);
    if (_smoke) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL ok = [self runSmoke];
            fprintf(ok ? stdout : stderr, "MinuteBar AppKit smoke %s\n", ok ? "passed" : "failed");
            exit(ok ? EXIT_SUCCESS : EXIT_FAILURE);
        });
        return;
    }
    EventTypeSpec hotkeyEvent = {kEventClassKeyboard, kEventHotKeyPressed};
    if (InstallEventHandler(GetApplicationEventTarget(), HotkeyEvent, 1, &hotkeyEvent,
                            (__bridge void *)self, &_hotkeyHandler) == noErr) {
        [self installShortcut:_clock.shortcut];
    } else {
        [self showMessage:@"The global shortcut is unavailable."];
    }
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(woke:)
                                                           name:NSWorkspaceDidWakeNotification object:nil];
    [self refreshClock];
    [self scheduleTick];
}

- (void)applicationWillTerminate:(__unused NSNotification *)notification {
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [_tick invalidate];
    if (_hotkey) UnregisterEventHotKey(_hotkey);
    if (_hotkeyHandler) RemoveEventHandler(_hotkeyHandler);
    if (_engine) {
        mb_close(_engine);
        _engine = NULL;
    }
}

- (void)buildStatusItem {
    _status = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    _status.button.image = [NSImage imageWithSystemSymbolName:@"checkmark.circle" accessibilityDescription:@"MinuteBar"];
    _status.button.image.template = YES;
    _status.button.imagePosition = NSImageLeft;
    _status.button.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
    _status.button.target = self;
    _status.button.action = @selector(togglePopover:);
    [_status.button setAccessibilityLabel:@"MinuteBar"];
    _status.button.toolTip = @"MinuteBar";
}

- (void)buildPopover {
    _popover = [NSPopover new];
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.delegate = self;
    _popover.contentSize = NSMakeSize(PanelWidth, PanelHeight);
    NSViewController *controller = [NSViewController new];
    TopView *root = [[TopView alloc] initWithFrame:NSMakeRect(0, 0, PanelWidth, PanelHeight)];
    controller.view = root;
    _popover.contentViewController = controller;

    NSImageView *mark = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"checkmark.circle.fill"
                                                                           accessibilityDescription:nil]];
    mark.contentTintColor = NSColor.controlAccentColor;
    mark.frame = NSMakeRect(18, 21, 23, 23);
    [root addSubview:mark];
    [root addSubview:Label(@"MinuteBar", 22, NSFontWeightBold, NSColor.labelColor, NSMakeRect(50, 16, 210, 31))];
    _settings = IconButton(@"ellipsis.circle", @"MinuteBar settings", self, @selector(settings:), NSMakeRect(301, 17, 36, 30));
    [root addSubview:_settings];
    _tabs = [NSSegmentedControl segmentedControlWithLabels:@[@"Tasks", @"Timer", @"Stopwatch"]
                                           trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changeTab:)];
    _tabs.segmentDistribution = NSSegmentDistributionFillEqually;
    _tabs.selectedSegment = 0;
    _tabs.frame = NSMakeRect(18, 59, 318, 29);
    [root addSubview:_tabs];

    _pages = @[[self taskPage], [self timerPage], [self stopwatchPage]];
    for (NSView *page in _pages) [root addSubview:page];
    AddSeparator(root, 405);
    _notice = Label(@"", 11, NSFontWeightRegular, NSColor.secondaryLabelColor, NSMakeRect(19, 412, 316, 32));
    _notice.maximumNumberOfLines = 2;
    _notice.lineBreakMode = NSLineBreakByWordWrapping;
    [root addSubview:_notice];
    [self changeTab:nil];
    [self refreshFull];
    if (_clock.duration_s != 300) {
        _duration.stringValue = ClockText(_clock.duration_s * 1000, NO, NO);
    }
    if (_message.length) [self showMessage:_message];
    else [self showShortcutHint];
}

- (TopView *)page {
    return [[TopView alloc] initWithFrame:NSMakeRect(0, 96, PanelWidth, 305)];
}

- (void)mountTable:(NSTableView *)table inPage:(NSView *)page frame:(NSRect)frame {
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:frame];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    table.headerView = nil;
    table.backgroundColor = NSColor.clearColor;
    table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    table.dataSource = self;
    table.delegate = self;
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"main"];
    column.width = NSWidth(frame);
    [table addTableColumn:column];
    scroll.documentView = table;
    [page addSubview:scroll];
}

- (NSView *)taskPage {
    TopView *page = [self page];
    _taskEntry = [[NSTextField alloc] initWithFrame:NSMakeRect(19, 12, 266, 28)];
    _taskEntry.placeholderString = @"Add a task";
    _taskEntry.font = [NSFont systemFontOfSize:14];
    [_taskEntry setAccessibilityLabel:@"New task"];
    _taskEntry.target = self;
    _taskEntry.action = @selector(addTask:);
    _taskEntry.cell.sendsActionOnEndEditing = NO;
    [page addSubview:_taskEntry];
    [page addSubview:TextButton(@"Add", self, @selector(addTask:), NSMakeRect(288, 10, 49, 30))];

    _taskTable = [TaskTable new];
    _taskTable.rowHeight = 36;
    _taskTable.intercellSpacing = NSMakeSize(0, 2);
    _taskTable.target = self;
    _taskTable.doubleAction = @selector(editTask:);
    [_taskTable registerForDraggedTypes:@[TaskDrag]];
    [_taskTable setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
    [_taskTable setAccessibilityLabel:@"Tasks"];
    __weak MinuteBar *weakSelf = self;
    _taskTable.deleteSelection = ^{ [weakSelf deleteSelectedTask]; };
    _taskTable.moveSelection = ^(NSInteger offset) { [weakSelf moveSelectedTask:offset]; };
    [self mountTable:_taskTable inPage:page frame:NSMakeRect(16, 52, 322, 212)];
    _taskEmpty = Label(@"Your task list is empty", 14, NSFontWeightMedium, NSColor.secondaryLabelColor, NSMakeRect(22, 126, 310, 22));
    _taskEmpty.alignment = NSTextAlignmentCenter;
    [page addSubview:_taskEmpty];
    _taskCount = Label(@"", 12, NSFontWeightMedium, NSColor.secondaryLabelColor, NSMakeRect(19, 275, 174, 22));
    [page addSubview:_taskCount];
    [page addSubview:TextButton(@"Clear completed", self, @selector(clearDone:), NSMakeRect(208, 271, 129, 30))];
    return page;
}

- (NSView *)timerPage {
    TopView *page = [self page];
    _timerState = Label(@"Ready", 12, NSFontWeightSemibold, NSColor.secondaryLabelColor, NSMakeRect(18, 18, 318, 21));
    _timerState.alignment = NSTextAlignmentCenter;
    [page addSubview:_timerState];
    _timerDisplay = ClockLabel(NSMakeRect(18, 40, 318, 65));
    [page addSubview:_timerDisplay];
    _timerButton = TextButton(@"Start", self, @selector(toggleTimer:), NSMakeRect(66, 113, 138, 32));
    _timerButton.contentTintColor = NSColor.controlAccentColor;
    [page addSubview:_timerButton];
    _timerReset = TextButton(@"Reset", self, @selector(resetTimer:), NSMakeRect(211, 113, 78, 32));
    [page addSubview:_timerReset];
    AddSeparator(page, 162);

    [page addSubview:Label(@"Duration", 12, NSFontWeightSemibold, NSColor.labelColor, NSMakeRect(22, 176, 150, 20))];
    _duration = [[NSTextField alloc] initWithFrame:NSMakeRect(21, 200, 232, 27)];
    _duration.stringValue = @"5";
    _duration.placeholderString = @"Minutes or H:MM:SS";
    _duration.target = self;
    _duration.action = @selector(startTimer:);
    _duration.cell.sendsActionOnEndEditing = NO;
    [_duration setAccessibilityLabel:@"Countdown duration"];
    [page addSubview:_duration];
    [page addSubview:TextButton(@"Start new", self, @selector(startTimer:), NSMakeRect(258, 196, 77, 33))];
    NSArray *presets = @[@"1 min", @"5 min", @"15 min", @"25 min"];
    NSInteger minutes[] = {1, 5, 15, 25};
    for (NSUInteger i = 0; i < presets.count; i++) {
        NSButton *preset = TextButton(presets[i], self, @selector(timerPreset:), NSMakeRect(20 + 81 * i, 240, 72, 30));
        preset.tag = minutes[i];
        [page addSubview:preset];
    }
    [page addSubview:Label(@"Use minutes, M:SS, or H:MM:SS", 11, NSFontWeightRegular,
                           NSColor.secondaryLabelColor, NSMakeRect(22, 280, 310, 18))];
    return page;
}

- (NSView *)stopwatchPage {
    TopView *page = [self page];
    _watchDisplay = ClockLabel(NSMakeRect(18, 16, 318, 65));
    [page addSubview:_watchDisplay];
    _watchButton = TextButton(@"Start", self, @selector(toggleWatch:), NSMakeRect(19, 90, 126, 32));
    _watchButton.contentTintColor = NSColor.controlAccentColor;
    [page addSubview:_watchButton];
    _lapButton = TextButton(@"Lap", self, @selector(addLap:), NSMakeRect(152, 90, 88, 32));
    [page addSubview:_lapButton];
    _watchReset = TextButton(@"Reset", self, @selector(resetWatch:), NSMakeRect(247, 90, 88, 32));
    [page addSubview:_watchReset];
    AddSeparator(page, 140);
    [page addSubview:Label(@"Lap", 11, NSFontWeightSemibold, NSColor.secondaryLabelColor, NSMakeRect(23, 152, 80, 20))];
    NSTextField *split = Label(@"Split", 11, NSFontWeightSemibold, NSColor.secondaryLabelColor, NSMakeRect(117, 152, 88, 20));
    split.alignment = NSTextAlignmentRight;
    [page addSubview:split];
    NSTextField *total = Label(@"Total", 11, NSFontWeightSemibold, NSColor.secondaryLabelColor, NSMakeRect(219, 152, 104, 20));
    total.alignment = NSTextAlignmentRight;
    [page addSubview:total];
    _lapTable = [NSTableView new];
    _lapTable.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    _lapTable.rowHeight = 26;
    [_lapTable setAccessibilityLabel:@"Stopwatch laps"];
    [self mountTable:_lapTable inPage:page frame:NSMakeRect(19, 177, 316, 120)];
    _lapEmpty = Label(@"No laps recorded", 13, NSFontWeightMedium, NSColor.secondaryLabelColor, NSMakeRect(22, 213, 310, 22));
    _lapEmpty.alignment = NSTextAlignmentCenter;
    [page addSubview:_lapEmpty];
    return page;
}

- (void)showMessage:(NSString *)message {
    _message = [message copy];
    _notice.stringValue = message ?: @"";
    _notice.textColor = message.length ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
}

- (void)showShortcutHint {
    _message = nil;
    NSUInteger index = _clock.shortcut;
    _notice.textColor = NSColor.secondaryLabelColor;
    _notice.stringValue = index && _hotkey ? [NSString stringWithFormat:@"%@  Open MinuteBar", ShortcutNames[index]] : @"";
}

- (NSDictionary *)apply:(NSDictionary *)action {
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:action options:0 error:nil];
    NSString *payload = [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding];
    return ReadJSON(mb_apply(_engine, payload.UTF8String));
}

- (BOOL)perform:(NSDictionary *)action {
    NSDictionary *result = [self apply:action];
    if (result[@"error"]) {
        [self showMessage:result[@"error"]];
        return NO;
    }
    [self refreshFull];
    [self refreshClock];
    [self showShortcutHint];
    [self scheduleTick];
    return YES;
}

- (void)refreshFull {
    NSDictionary *lists = ReadJSON(mb_lists(_engine));
    NSArray *tasks = lists[@"tasks"], *laps = lists[@"laps"];
    if (![_tasks isEqualToArray:tasks]) {
        _tasks = tasks;
        [_taskTable reloadData];
        _taskEmpty.hidden = _tasks.count != 0;
        NSUInteger open = 0;
        for (NSDictionary *task in _tasks) {
            if (![task[@"done"] boolValue]) open++;
        }
        _taskCount.stringValue = [NSString stringWithFormat:@"%lu open · %lu done", open, _tasks.count - open];
    }
    if (![_laps isEqualToArray:laps]) {
        _laps = laps;
        [_lapTable reloadData];
        _lapEmpty.hidden = _laps.count != 0;
    }
}

- (void)refreshClock {
    _clock = mb_clocks(_engine);
    if (_clock.timer_running && !_clock.timer_ms &&
        (!_retryAt || _retryAt.timeIntervalSinceNow <= 0)) {
        NSDictionary *result = [self apply:@{@"action": @"finish_timer"}];
        if (result[@"error"]) {
            _retryAt = [NSDate dateWithTimeIntervalSinceNow:5];
            [self showMessage:result[@"error"]];
        } else if ([result[@"changed"] boolValue]) {
            if (_retryAt) [self showShortcutHint];
            _retryAt = nil;
            _clock = mb_clocks(_engine);
            [self alertTimerFinished];
        }
    }

    BOOL running = _clock.timer_running, finished = _clock.timer_finished;
    BOOL watching = _clock.watch_running;
    uint64_t remaining = _clock.timer_ms;
    uint64_t elapsed = _clock.watch_ms;
    BOOL renderPanel = _popover.isShown || _smoke;
    if (renderPanel && _tabs.selectedSegment == 1) {
        uint64_t display = running || remaining || finished ? remaining : ParseDuration(_duration.stringValue) * 1000;
        NSString *text = ClockText(display, YES, NO);
        if (![_timerDisplay.stringValue isEqualToString:text]) _timerDisplay.stringValue = text;
        _timerState.stringValue = finished ? @"Time’s up" : (running ? @"Counting down" : (remaining ? @"Paused" : @"Ready"));
        _timerState.textColor = finished ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
        _timerButton.title = running ? @"Pause" : (remaining ? @"Resume" : (finished ? @"Repeat" : @"Start"));
        _timerReset.enabled = running || remaining || finished;
    }
    if (renderPanel && _tabs.selectedSegment == 2) {
        NSString *text = ClockText(elapsed, NO, YES);
        if (![_watchDisplay.stringValue isEqualToString:text]) _watchDisplay.stringValue = text;
        _watchButton.title = watching ? @"Pause" : (elapsed ? @"Resume" : @"Start");
        _lapButton.enabled = watching;
        _watchReset.enabled = watching || elapsed || _laps.count;
    }

    BOOL statusShowsTimer = _clock.show_clock && (running || finished);
    NSString *title = @"";
    if (statusShowsTimer) title = ClockText(remaining, YES, NO);
    else if (_clock.show_clock && watching) title = ClockText(elapsed, NO, NO);
    if (![_status.button.title isEqualToString:title] || _statusShowsTimer != statusShowsTimer) {
        _statusShowsTimer = statusShowsTimer;
        _status.button.title = title;
        [_status.button setAccessibilityLabel:title.length
            ? [NSString stringWithFormat:@"MinuteBar, %@ %@", statusShowsTimer ? @"timer" : @"stopwatch", title]
            : @"MinuteBar"];
    }
    if (_statusShowsFinished != finished) {
        _statusShowsFinished = finished;
        _status.button.toolTip = finished ? @"MinuteBar · Time’s up" : @"MinuteBar";
    }
}

- (void)scheduleTick {
    [_tick invalidate];
    _tick = nil;
    BOOL menuClock = _clock.show_clock;
    BOOL running = _clock.timer_running, finished = _clock.timer_finished;
    BOOL watchVisible = _popover.isShown && _tabs.selectedSegment == 2;
    uint64_t delay = UINT64_MAX;
    if (running) {
        uint64_t remaining = _clock.timer_ms;
        if (!remaining) {
            delay = _retryAt ? (uint64_t)(MAX(0.05, _retryAt.timeIntervalSinceNow) * 1000) : 50;
        } else if (menuClock || (_popover.isShown && _tabs.selectedSegment == 1)) {
            delay = (remaining - 1) % 1000 + 1;
        } else {
            delay = remaining;
        }
    }
    if (_clock.watch_running && (watchVisible || (menuClock && !running && !finished))) {
        uint64_t step = watchVisible ? 100 : 1000;
        delay = MIN(delay, step - _clock.watch_ms % step);
    }
    if (delay == UINT64_MAX) return;
    NSTimeInterval interval = MAX(0.020, delay / 1000.0);
    _tick = [NSTimer timerWithTimeInterval:interval target:self selector:@selector(tick:) userInfo:nil repeats:NO];
    _tick.tolerance = MIN(0.05, interval / 10);
    [NSRunLoop.mainRunLoop addTimer:_tick forMode:NSRunLoopCommonModes];
}

- (void)tick:(__unused NSTimer *)timer {
    [self refreshClock];
    [self scheduleTick];
}

- (void)woke:(__unused NSNotification *)notification {
    dispatch_async(dispatch_get_main_queue(), ^{ [self tick:nil]; });
}

- (void)togglePopover:(__unused id)sender {
    if (_popover.isShown) {
        [_popover performClose:nil];
        return;
    }
    if (!_popover) [self buildPopover];
    [_popover showRelativeToRect:_status.button.bounds ofView:_status.button preferredEdge:NSRectEdgeMinY];
    SEL activate = @selector(activate);
    if ([NSApp respondsToSelector:activate]) {
        [NSApp performSelector:@selector(activate)];
    } else {
        [NSApp activateIgnoringOtherApps:YES];
    }
    [self focusCurrentTab];
    [self tick:nil];
}

- (void)popoverDidClose:(__unused NSNotification *)notification { [self tick:nil]; }

- (void)focusCurrentTab {
    if (_tabs.selectedSegment == 0 && _popover.isShown) {
        [_popover.contentViewController.view.window makeFirstResponder:_taskEntry];
    }
}

- (void)changeTab:(__unused id)sender {
    for (NSUInteger index = 0; index < _pages.count; index++) {
        _pages[index].hidden = index != (NSUInteger)_tabs.selectedSegment;
    }
    [self focusCurrentTab];
    [self tick:nil];
}

- (void)addTask:(__unused id)sender {
    if ([self perform:@{@"action": @"add", @"title": _taskEntry.stringValue}]) {
        _taskEntry.stringValue = @"";
        [_taskTable scrollRowToVisible:(NSInteger)_tasks.count - 1];
        [self focusCurrentTab];
    }
}

- (void)toggleTask:(NSButton *)sender { [self perform:@{@"action": @"toggle", @"index": @(sender.tag)}]; }
- (void)deleteTask:(NSButton *)sender { [self perform:@{@"action": @"delete", @"index": @(sender.tag)}]; }
- (void)clearDone:(__unused id)sender { [self perform:@{@"action": @"clear_done"}]; }

- (void)deleteSelectedTask {
    if (_taskTable.selectedRow >= 0) [self perform:@{@"action": @"delete", @"index": @(_taskTable.selectedRow)}];
}

- (void)moveSelectedTask:(NSInteger)offset {
    NSInteger from = _taskTable.selectedRow, to = from + offset;
    if (from < 0 || to < 0 || to >= (NSInteger)_tasks.count) return;
    if ([self perform:@{@"action": @"move", @"from": @(from), @"to": @(to)}]) {
        [_taskTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)to] byExtendingSelection:NO];
        [_taskTable scrollRowToVisible:to];
    }
}

- (void)editTask:(__unused id)sender {
    NSInteger index = _taskTable.clickedRow;
    if (index < 0 || (NSUInteger)index >= _tasks.count) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Edit task";
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 268, 27)];
    field.stringValue = _tasks[(NSUInteger)index][@"title"];
    [field setAccessibilityLabel:@"Task title"];
    alert.accessoryView = field;
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert.window setInitialFirstResponder:field];
    _popover.behavior = NSPopoverBehaviorApplicationDefined;
    NSModalResponse response = [alert runModal];
    _popover.behavior = NSPopoverBehaviorTransient;
    if (response == NSAlertFirstButtonReturn) {
        [self perform:@{@"action": @"edit", @"index": @(index), @"title": field.stringValue}];
    }
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return table == _taskTable ? (NSInteger)_tasks.count : (NSInteger)_laps.count;
}

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    if (table == _taskTable) {
        NSDictionary *task = _tasks[(NSUInteger)row];
        BOOL done = [task[@"done"] boolValue];
        NSString *title = task[@"title"];
        CGFloat width = column.width;
        NSView *cell = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, width, 36)];
        NSButton *check = [NSButton checkboxWithTitle:@"" target:self action:@selector(toggleTask:)];
        check.frame = NSMakeRect(7, 7, 25, 22);
        check.tag = row;
        check.state = done ? NSControlStateValueOn : NSControlStateValueOff;
        [check setAccessibilityLabel:[NSString stringWithFormat:@"%@ %@", done ? @"Reopen" : @"Complete", title]];
        [cell addSubview:check];
        NSTextField *label = Label(title, 14, NSFontWeightMedium, NSColor.labelColor, NSMakeRect(37, 8, width - 73, 20));
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.toolTip = title;
        if (done) {
            label.attributedStringValue = [[NSAttributedString alloc] initWithString:title attributes:@{
                NSStrikethroughStyleAttributeName: @(NSUnderlineStyleSingle),
                NSForegroundColorAttributeName: NSColor.secondaryLabelColor,
                NSFontAttributeName: label.font
            }];
        }
        [cell addSubview:label];
        NSButton *remove = IconButton(@"xmark", @"Delete task", self, @selector(deleteTask:), NSMakeRect(width - 32, 6, 26, 24));
        remove.contentTintColor = NSColor.secondaryLabelColor;
        remove.tag = row;
        [remove setAccessibilityLabel:[NSString stringWithFormat:@"Delete %@", title]];
        [cell addSubview:remove];
        return cell;
    }

    NSUInteger index = _laps.count - (NSUInteger)row - 1;
    uint64_t total = _laps[index].unsignedLongLongValue;
    uint64_t previous = index ? _laps[index - 1].unsignedLongLongValue : 0;
    NSView *cell = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, column.width, 26)];
    [cell addSubview:Label([NSString stringWithFormat:@"%lu", index + 1], 12, NSFontWeightMedium,
                           NSColor.secondaryLabelColor, NSMakeRect(4, 4, 65, 18))];
    for (NSUInteger i = 0; i < 2; i++) {
        NSTextField *value = Label(ClockText(i ? total : total - previous, NO, YES), 13, NSFontWeightMedium,
                                  NSColor.labelColor, NSMakeRect(i ? column.width - 115 : 83, 4, i ? 102 : 103, 18));
        value.alignment = NSTextAlignmentRight;
        value.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium];
        [cell addSubview:value];
    }
    return cell;
}

- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    if (table != _taskTable || row < 0) return nil;
    NSPasteboardItem *item = [NSPasteboardItem new];
    [item setString:[NSString stringWithFormat:@"%ld", row] forType:TaskDrag];
    return item;
}

- (NSDragOperation)tableView:(NSTableView *)table validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row proposedDropOperation:(__unused NSTableViewDropOperation)operation {
    if (table != _taskTable || info.draggingSource != table || row < 0 || (NSUInteger)row > _tasks.count) {
        return NSDragOperationNone;
    }
    [table setDropRow:row dropOperation:NSTableViewDropAbove];
    return NSDragOperationMove;
}

- (BOOL)tableView:(NSTableView *)table acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation {
    if (info.draggingSource != table || table != _taskTable || operation != NSTableViewDropAbove) return NO;
    NSString *source = [info.draggingPasteboard stringForType:TaskDrag];
    if (!source) return NO;
    NSInteger from = source.integerValue;
    NSInteger to = row > from ? row - 1 : row;
    return [self perform:@{@"action": @"move", @"from": @(from), @"to": @(to)}];
}

- (void)startTimer:(__unused id)sender {
    uint64_t seconds = ParseDuration(_duration.stringValue);
    if ([self perform:@{@"action": @"start_timer", @"seconds": @(seconds)}]) [self askForAlerts];
}

- (void)timerPreset:(NSButton *)sender {
    _duration.stringValue = [NSString stringWithFormat:@"%ld", sender.tag];
    [self startTimer:nil];
}

- (void)toggleTimer:(__unused id)sender {
    if (!_clock.timer_running && !_clock.timer_ms &&
        !_clock.timer_finished) {
        [self startTimer:nil];
        return;
    }
    if ([self perform:@{@"action": @"toggle_timer"}] && _clock.timer_running) [self askForAlerts];
}

- (void)resetTimer:(__unused id)sender { [self perform:@{@"action": @"reset_timer"}]; }
- (void)toggleWatch:(__unused id)sender { [self perform:@{@"action": @"toggle_watch"}]; }
- (void)addLap:(__unused id)sender {
    if ([self perform:@{@"action": @"lap"}]) [_lapTable scrollRowToVisible:0];
}
- (void)resetWatch:(__unused id)sender { [self perform:@{@"action": @"reset_watch"}]; }

- (void)askForAlerts {
    if (_smoke || ![NSBundle.mainBundle.bundleURL.pathExtension isEqualToString:@"app"]) return;
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    center.delegate = self;
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus == UNAuthorizationStatusNotDetermined) {
            [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                                  completionHandler:^(__unused BOOL granted, __unused NSError *error) {}];
        }
    }];
}

- (void)userNotificationCenter:(__unused UNUserNotificationCenter *)center
       willPresentNotification:(__unused UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound);
}

- (void)alertTimerFinished {
    if (_smoke) return;
    if (![NSBundle.mainBundle.bundleURL.pathExtension isEqualToString:@"app"]) {
        NSBeep();
        return;
    }
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    center.delegate = self;
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus != UNAuthorizationStatusAuthorized &&
            settings.authorizationStatus != UNAuthorizationStatusProvisional) {
            dispatch_async(dispatch_get_main_queue(), ^{ NSBeep(); });
            return;
        }
        UNMutableNotificationContent *content = [UNMutableNotificationContent new];
        content.title = @"Time’s up";
        content.sound = UNNotificationSound.defaultSound;
        UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString
                                                                              content:content trigger:nil];
        [center addNotificationRequest:request withCompletionHandler:^(NSError *error) {
            if (error) dispatch_async(dispatch_get_main_queue(), ^{ NSBeep(); });
        }];
    }];
}

- (void)settings:(__unused id)sender {
    NSMenu *menu = [NSMenu new];
    NSMenuItem *clock = [menu addItemWithTitle:@"Show active clock in menu bar" action:@selector(toggleMenuClock:) keyEquivalent:@""];
    clock.target = self;
    clock.state = _clock.show_clock ? NSControlStateValueOn : NSControlStateValueOff;

    NSMenuItem *shortcutItem = [menu addItemWithTitle:@"Global shortcut" action:nil keyEquivalent:@""];
    shortcutItem.submenu = [NSMenu new];
    for (NSUInteger i = 0; i < sizeof(ShortcutNames) / sizeof(ShortcutNames[0]); i++) {
        NSMenuItem *option = [shortcutItem.submenu addItemWithTitle:ShortcutNames[i] action:@selector(changeShortcut:) keyEquivalent:@""];
        option.target = self;
        option.tag = (NSInteger)i;
        option.state = i == _clock.shortcut ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *quit = [menu addItemWithTitle:@"Quit MinuteBar" action:@selector(terminate:) keyEquivalent:@"q"];
    quit.target = NSApp;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(_settings.bounds)) inView:_settings];
}

- (void)toggleMenuClock:(__unused id)sender { [self perform:@{@"action": @"toggle_menu_clock"}]; }

- (BOOL)installShortcut:(NSUInteger)index {
    if (!index) {
        if (_hotkey) UnregisterEventHotKey(_hotkey);
        _hotkey = NULL;
        [self showShortcutHint];
        return YES;
    }
    if (!_hotkeyHandler) return NO;
    EventHotKeyRef candidate = NULL;
    EventHotKeyID identifier = {'MnBr', 1};
    UInt32 key = index <= 2 ? kVK_Space : kVK_ANSI_X;
    UInt32 modifiers = controlKey | (index % 2 ? shiftKey : optionKey);
    if (RegisterEventHotKey(key, modifiers, identifier, GetApplicationEventTarget(), 0, &candidate) != noErr) {
        [self showMessage:@"That shortcut is in use. Choose another in settings."];
        return NO;
    }
    if (_hotkey) UnregisterEventHotKey(_hotkey);
    _hotkey = candidate;
    [self showShortcutHint];
    return YES;
}

- (void)changeShortcut:(NSMenuItem *)item {
    NSUInteger previous = _clock.shortcut;
    if ((NSUInteger)item.tag == previous && _hotkey) return;
    if (![self installShortcut:(NSUInteger)item.tag]) return;
    if (![self perform:@{@"action": @"shortcut", @"index": @(item.tag)}]) [self installShortcut:previous];
}

- (BOOL)runSmoke {
    if (!_engine) return NO;
    [self tick:nil];
    if (_popover || _tick) return NO;
    [self buildPopover];
    BOOL ok = [self smokeControls];
    [_tick invalidate];
    mb_close(_engine);
    _engine = NULL;
    if (ok && [self openEngineAt:_dataDirectory]) {
        [self refreshFull];
        _clock = mb_clocks(_engine);
        ok = _tasks.count == 1 && [_tasks.firstObject[@"title"] isEqualToString:@"Ship MinuteBar"]
            && _clock.timer_finished && !_clock.watch_running && _laps.count == 1;
    } else {
        ok = NO;
    }
    if (_engine) mb_close(_engine);
    _engine = NULL;
    [NSFileManager.defaultManager removeItemAtURL:_dataDirectory error:nil];
    return ok;
}

- (BOOL)smokeControls {
    if (ParseDuration(@"1:02:03") != 3723 || ParseDuration(@"1:60") || ParseDuration(@"1440")) return NO;
    _taskEntry.stringValue = @"Ship MinuteBar";
    [self addTask:nil];
    _taskEntry.stringValue = @"Completed task";
    [self addTask:nil];
    [_taskTable selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    NSEvent *up = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:(NSEventModifierFlagOption | NSEventModifierFlagNumericPad | NSEventModifierFlagFunction)
                                timestamp:0 windowNumber:0 context:nil characters:@"\uF700" charactersIgnoringModifiers:@"\uF700"
                                isARepeat:NO keyCode:126];
    [_taskTable keyDown:up];
    if (![_tasks.firstObject[@"title"] isEqualToString:@"Completed task"]) return NO;
    NSView *cell = [self tableView:_taskTable viewForTableColumn:_taskTable.tableColumns.firstObject row:0];
    [(NSButton *)cell.subviews.firstObject performClick:nil];
    [self clearDone:nil];
    if (_tasks.count != 1 || _taskTable.numberOfRows != 1) return NO;

    _tabs.selectedSegment = 1;
    [self changeTab:nil];
    _duration.stringValue = @"0:01";
    [_timerButton performClick:nil];
    _tabs.selectedSegment = 2;
    [self changeTab:nil];
    [_watchButton performClick:nil];
    [_lapButton performClick:nil];
    [self toggleMenuClock:nil];
    if (!_tick || !_clock.watch_running || [_status.button.title length]) return NO;
    if (!_clock.timer_running || !_clock.watch_running || _lapTable.numberOfRows != 1) return NO;
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.25]];
    if (!_clock.timer_finished || _tick || ![_watchButton.title isEqualToString:@"Pause"]) return NO;
    [_watchButton performClick:nil];
    BOOL watchPaused = [_watchButton.title isEqualToString:@"Resume"];
    _tabs.selectedSegment = 1;
    [self changeTab:nil];
    return watchPaused && [_timerState.stringValue isEqualToString:@"Time’s up"];
}
@end

int mb_run(bool smoke) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) MinuteBar *app = [[MinuteBar alloc] initWithSmoke:smoke];
        NSApp.delegate = app;
        [NSApp run];
        return 0;
    }
}
