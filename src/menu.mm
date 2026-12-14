#import <UIKit/UIKit.h>
#include "patch.h"
#include "icon_b64.h"

@interface YwpMenu : NSObject
+ (void)install;
@end

@interface YwpPanel : UIView
@end

@implementation YwpPanel
- (instancetype)initWithFrame:(CGRect)f {
  self = [super initWithFrame:f];
  if (!self) return nil;
  self.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.92];
  self.layer.cornerRadius = 14;
  self.clipsToBounds = YES;
  UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, f.size.width - 50, 28)];
  t.text = @"YWP Mod (native)";
  t.textColor = UIColor.whiteColor;
  t.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
  [self addSubview:t];
  UIButton *x = [UIButton buttonWithType:UIButtonTypeSystem];
  x.frame = CGRectMake(f.size.width - 44, 6, 36, 32);
  [x setTitle:@"X" forState:UIControlStateNormal];
  [x setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
  [x addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
  [self addSubview:x];
  UIScrollView *sc = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 40, f.size.width, f.size.height - 40)];
  [self addSubview:sc];
  struct I { const char *k; const char *l; };
  const struct I items[] = {
    {"speed3","3x Speed"},{"onepan","One Hit"},{"invincible","Invincible"},
    {"skill","Instant Skill"},{"fever","Instant Fever"},{"bonus","Bonus"},
    {"nodrop","No Drop"},{"straight","Straight"},{"result_skip","Result Skip"},
  };
  CGFloat y = 4;
  for (size_t i = 0; i < sizeof(items)/sizeof(items[0]); i++) {
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, y, f.size.width, 44)];
    UILabel *lb = [[UILabel alloc] initWithFrame:CGRectMake(14, 0, f.size.width - 80, 44)];
    lb.text = [NSString stringWithUTF8String:items[i].l];
    lb.textColor = UIColor.whiteColor;
    lb.font = [UIFont systemFontOfSize:14];
    [row addSubview:lb];
    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(f.size.width - 40, 22);
    sw.accessibilityIdentifier = [NSString stringWithUTF8String:items[i].k];
    [sw addTarget:self action:@selector(tog:) forControlEvents:UIControlEventValueChanged];
    [row addSubview:sw];
    [sc addSubview:row];
    y += 44;
  }
  sc.contentSize = CGSizeMake(f.size.width, y + 8);
  return self;
}
- (void)tog:(UISwitch *)sw {
  bool ok = ywp_apply(sw.accessibilityIdentifier.UTF8String, sw.isOn);
  NSString *msg = [NSString stringWithFormat:@"%s\n%s", ok ? "OK" : "FAIL", ywp_err()];
  UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Patch" message:msg preferredStyle:UIAlertControllerStyleAlert];
  [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
  UIViewController *r = self.window.rootViewController;
  while (r.presentedViewController) r = r.presentedViewController;
  if (r) [r presentViewController:ac animated:YES completion:nil];
  if (!ok && sw.isOn) sw.on = NO;
}
- (void)close { self.hidden = YES; }
@end

@implementation YwpMenu
+ (void)install {
  UIWindow *win = nil;
  if (@available(iOS 13.0, *)) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
      if (sc.activationState != UISceneActivationStateForegroundActive) continue;
      if (![sc isKindOfClass:[UIWindowScene class]]) continue;
      for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.isKeyWindow) { win = w; break; }
      if (!win) win = ((UIWindowScene *)sc).windows.firstObject;
      if (win) break;
    }
  }
  if (!win) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    win = UIApplication.sharedApplication.keyWindow;
#pragma clang diagnostic pop
  }
  if (!win) return;
  ywp_init();

  UIButton *fab = [UIButton buttonWithType:UIButtonTypeCustom];
  fab.frame = CGRectMake(12, 120, 56, 56);
  fab.layer.cornerRadius = 28;
  fab.clipsToBounds = YES;
  fab.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.35];
  if (kMenuIconPNGBase64[0]) {
    NSData *d = [[NSData alloc] initWithBase64EncodedString:[NSString stringWithUTF8String:kMenuIconPNGBase64] options:0];
    UIImage *img = [UIImage imageWithData:d];
    if (img) {
      [fab setImage:img forState:UIControlStateNormal];
      fab.imageView.contentMode = UIViewContentModeScaleAspectFill;
      fab.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
      fab.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
    }
  } else {
    [fab setTitle:@"M" forState:UIControlStateNormal];
    [fab setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
  }
  fab.tag = 94002;
  YwpPanel *panel = [[YwpPanel alloc] initWithFrame:CGRectMake(16, 180, 280, 400)];
  panel.hidden = YES;
  panel.tag = 94001;
  [fab addTarget:self action:@selector(fab:) forControlEvents:UIControlEventTouchUpInside];
  [fab addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
  [win addSubview:panel];
  [win addSubview:fab];
}
+ (void)fab:(UIButton *)s {
  UIView *p = [s.superview viewWithTag:94001];
  if (p) p.hidden = !p.hidden;
}
+ (void)pan:(UIPanGestureRecognizer *)g {
  UIView *v = g.view;
  CGPoint t = [g translationInView:v.superview];
  v.center = CGPointMake(v.center.x + t.x, v.center.y + t.y);
  [g setTranslation:CGPointZero inView:v.superview];
}
@end

__attribute__((constructor))
static void entry(void) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{ [YwpMenu install]; });
}
