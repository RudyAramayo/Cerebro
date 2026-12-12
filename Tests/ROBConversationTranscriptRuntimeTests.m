/// clang -fobjc-arc -framework AppKit ROBConversationTranscriptRuntimeTests.m -o transcript-test
/// transcript-test /path/to/Cerebro.app/Contents/MacOS/Cerebro.debug.dylib
/// Uses the production table delegate with synthetic messages and an offscreen window.
#import <AppKit/AppKit.h>
#import <dlfcn.h>

static void check(BOOL passed, NSString *message) {
    if (!passed) {
        fprintf(stderr, "FAILED: %s\n", message.UTF8String);
        exit(1);
    }
}

static CGFloat checkRows(NSTableView *table, NSArray<NSString *> *lines) {
    for (NSInteger row = 0; row < table.numberOfRows; row++) {
        [table scrollRowToVisible:row];
        // Let the offscreen window retile recycled cells before asking for one.
        [table.window displayIfNeeded];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        [table layoutSubtreeIfNeeded];
        NSView *cell = [table viewAtColumn:0 row:row makeIfNecessary:YES];
        [cell layoutSubtreeIfNeeded];
        NSView *bubble = [cell valueForKey:@"bubbleBackgroundView"];
        NSTextField *label = [cell valueForKey:@"bubbleLabel"];
        NSString *context = [NSString stringWithFormat:@"row %ld, column %.0f", row, table.tableColumns.firstObject.width];
        check([label.stringValue isEqualToString:lines[row]], [@"Complete message text: " stringByAppendingString:context]);
        check(label.selectable && label.maximumNumberOfLines == 0, @"Text supports selection and unlimited lines");
        check(NSWidth(cell.bounds) == table.tableColumns.firstObject.width, @"Cell took the current column width");
        check(NSContainsRect(cell.bounds, bubble.frame), [@"Background fits cell: " stringByAppendingString:context]);
        check(NSContainsRect(bubble.bounds, label.frame), [@"Field fits background: " stringByAppendingString:context]);
        CGFloat required = [label.cell cellSizeForBounds:NSMakeRect(0, 0, NSWidth(label.bounds), CGFLOAT_MAX)].height;
        check(NSHeight(label.bounds) >= ceil(required),
              [NSString stringWithFormat:@"Text needs %.0f pt, got %.0f pt (%@)", required, NSHeight(label.bounds), context]);
        check(NSMinY(label.frame) >= 8 && NSHeight(bubble.bounds) - NSMaxY(label.frame) >= 8, @"Both text edges are padded");
        if (row == table.numberOfRows - 1) {
            NSRect labelRect = [label convertRect:label.bounds toView:table];
            NSRect finalLine = NSMakeRect(NSMinX(labelRect), NSMaxY(labelRect) - 17, NSWidth(labelRect), 17);
            [table scrollRectToVisible:finalLine];
            check(NSContainsRect(table.visibleRect, finalLine), [NSString stringWithFormat:@"Can scroll the last reply line %@ into visible rect %@ (%@)", NSStringFromRect(finalLine), NSStringFromRect(table.visibleRect), context]);
        }
    }
    return NSHeight([table rectOfRow:table.numberOfRows - 1]);
}

int main(int argc, char **argv) { @autoreleasepool {
    check(argc == 2, @"Pass the built Cerebro debug dylib");
    if (!dlopen(argv[1], RTLD_NOW | RTLD_LOCAL)) {
        fprintf(stderr, "Could not load Cerebro: %s\n", dlerror());
        return 1;
    }
    [NSApplication sharedApplication];
    NSString *paragraph = @"The morning clouds lift by midday. Pack a layer if you will be outside after sunset. ";
    NSString *longReply = [NSString stringWithFormat:@"%@\n\n• Morning: cool\n• Afternoon: mild ☀️\n• 晚上：有云\n%@\nThe final sentence fits.",
        [@"" stringByPaddingToLength:1650 withString:paragraph startingAtIndex:0],
        [@"" stringByPaddingToLength:180 withString:@"abcdefgh" startingAtIndex:0]];
    NSArray *lines = @[@"Hello!", @"Can you tell me the forecast?", longReply, longReply];
    NSMutableArray *messages = [NSMutableArray array];
    for (NSUInteger i = 0; i < lines.count; i++) {
        id message = [NSClassFromString(@"ROBConversationMessage") new];
        [message setValue:lines[i] forKey:@"text"];
        [message setValue:@(i == 1 || i == 2) forKey:@"fromUser"];
        [message setValue:NSDate.date forKey:@"date"];
        [messages addObject:message];
    }
    id controller = [NSClassFromString(@"ROBMainViewController") new];
    [controller setValue:messages forKey:@"conversationMessages"];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 674, 290)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:window.contentView.bounds];
    window.contentView = scroll;
    NSTableView *table = [[NSTableView alloc] initWithFrame:scroll.contentView.bounds];
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"Conversation"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    column.width = scroll.contentSize.width;
    [table addTableColumn:column];
    table.headerView = nil;
    table.intercellSpacing = NSMakeSize(0, 4);
    table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    table.autoresizingMask = NSViewWidthSizable;
    table.dataSource = controller;
    table.delegate = controller;
    scroll.documentView = table;
    scroll.hasVerticalScroller = YES;
    [controller setValue:table forKey:@"conversationTableView"];
    [table reloadData];
    [window.contentView layoutSubtreeIfNeeded];
    CGFloat wide = checkRows(table, lines);
    [window setContentSize:NSMakeSize(360, 290)];
    [window.contentView layoutSubtreeIfNeeded];
    CGFloat narrow = checkRows(table, lines);
    check(narrow > wide, @"Narrower window rewraps existing messages and grows cached rows");
    [window setContentSize:NSMakeSize(674, 290)];
    [window.contentView layoutSubtreeIfNeeded];
    check(checkRows(table, lines) == wide, @"Restoring the window width restores row heights");
    printf("Main AI transcript passed at wide, narrow, and restored widths. Long reply row: %.0f / %.0f pt.\n", wide, narrow);
    return 0;
} }
