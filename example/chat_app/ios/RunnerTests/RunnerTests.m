@import XCTest;
@import integration_test;

INTEGRATION_TEST_IOS_RUNNER(RunnerTests)

// Flutter executes the Dart suite before materializing its XCTest results.
// Keep the latest run's bounded evidence even when its assertions fail.
@implementation RunnerTests (ValidationAttachments)
- (void)tearDown {
  NSFileManager *files = NSFileManager.defaultManager;
  NSURL *documents = [files URLsForDirectory:NSDocumentDirectory
                                 inDomains:NSUserDomainMask].firstObject;
  [self llamadart_attachLatestRunIn:[documents URLByAppendingPathComponent:@"validation/runs" isDirectory:YES]
                         extensions:@[@"json", @"jsonl", @"csv", @"xml", @"html"]
                              names:@[]
                           maxBytes:2 * 1024 * 1024];
  // Test Lab returns no run directory on this path, and the app redirects
  // llama.cpp's stderr into this file, out of the console log.
  [self llamadart_attachLatestRunIn:[documents URLByAppendingPathComponent:@"validation/runs" isDirectory:YES]
                         extensions:@[]
                              names:@[@"stderr.log"]
                           maxBytes:8 * 1024 * 1024];
  // The image tests write their receipts and PNGs to the app cache
  // directory, which Test Lab does not collect on iOS.
  NSURL *caches = [files URLsForDirectory:NSCachesDirectory
                                inDomains:NSUserDomainMask].firstObject;
  [self llamadart_attachLatestRunIn:[caches URLByAppendingPathComponent:@"image_generation_e2e" isDirectory:YES]
                         extensions:@[@"json", @"png"]
                              names:@[]
                           maxBytes:16 * 1024 * 1024];
  [self llamadart_attachLatestRunIn:[caches URLByAppendingPathComponent:@"image_settings" isDirectory:YES]
                         extensions:@[@"json", @"jsonl", @"png"]
                              names:@[]
                           maxBytes:16 * 1024 * 1024];
  for (NSString *name in @[@"image_generation_e2e", @"image_settings"]) {
    NSURL *latest = [self llamadart_latestRunIn:[caches URLByAppendingPathComponent:name isDirectory:YES]];
    NSURL *spool = [latest URLByAppendingPathComponent:@"ddp-image-evidence.log"];
    NSNumber *size = nil;
    [spool getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    if (size == nil || size.unsignedLongLongValue > 256 * 1024) continue;
    NSString *records = [NSString stringWithContentsOfURL:spool encoding:NSUTF8StringEncoding error:nil];
    for (NSString *line in [records componentsSeparatedByString:@"\n"]) {
      if ([line hasPrefix:@"LLAMADART_IMAGE_V1 "]) NSLog(@"%@", line);
    }
  }
  [super tearDown];
}

- (NSURL *)llamadart_latestRunIn:(NSURL *)runs {
  NSArray<NSURL *> *directories = [NSFileManager.defaultManager contentsOfDirectoryAtURL:runs
      includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
  return [[directories sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
    return [a.lastPathComponent compare:b.lastPathComponent];
  }] lastObject];
}

- (void)llamadart_attachLatestRunIn:(NSURL *)runs
                         extensions:(NSArray<NSString *> *)extensions
                              names:(NSArray<NSString *> *)names
                           maxBytes:(unsigned long long)maxBytes {
  NSFileManager *files = NSFileManager.defaultManager;
  NSURL *latest = [self llamadart_latestRunIn:runs];
  if (latest == nil) return;
  for (NSURL *url in [files contentsOfDirectoryAtURL:latest
      includingPropertiesForKeys:@[NSURLFileSizeKey] options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
    NSNumber *size = nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    if (size != nil && size.unsignedLongLongValue <= maxBytes &&
        ([extensions containsObject:url.pathExtension] ||
         [names containsObject:url.lastPathComponent])) {
      XCTAttachment *attachment = [XCTAttachment attachmentWithContentsOfFileAtURL:url];
      attachment.name = url.lastPathComponent;
      attachment.lifetime = XCTAttachmentLifetimeKeepAlways;
      [self addAttachment:attachment];
    }
  }
}
@end
