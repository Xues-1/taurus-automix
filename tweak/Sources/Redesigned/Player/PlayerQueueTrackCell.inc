@interface SGRQueueTrackCell : UITableViewCell <UIGestureRecognizerDelegate>
@property(nonatomic, weak) SGRPlayerQueueController *motionSheet;
- (UILayoutGuide *)artGuide;
@property (nonatomic, strong) SPTPlayerTrack *currentOccurrence;
@property (nonatomic) BOOL swipeEnabled;
@property (nonatomic, copy) void (^onSwipeAction)(SGRQueueTrackCell *cell, SGRPlayerQueueSwipeActionKind action);
- (void)updateBars;
- (void)resetSwipeAnimated:(BOOL)animated;
@end
@implementation SGRQueueTrackCell {
    UIPanGestureRecognizer *_swipePan;
    UIView *_swipeBackdrop;
    UIImageView *_swipeIcon;
    UIImpactFeedbackGenerator *_swipeHaptic;
    BOOL _swipeArmed;
    CGFloat _swipeOffset;
    SGRPlayerQueueSwipeActionKind _swipeAction;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) return nil;
    _swipePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleSwipePan:)];
    _swipePan.delegate = self;
    _swipePan.cancelsTouchesInView = YES;
    [self addGestureRecognizer:_swipePan];
    return self;
}
- (void)ensureSwipeViews {
    if (_swipeBackdrop) return;
    _swipeBackdrop = [UIView new];
    _swipeBackdrop.clipsToBounds = YES;
    _swipeBackdrop.hidden = YES;
    _swipeBackdrop.userInteractionEnabled = NO;
    _swipeBackdrop.isAccessibilityElement = NO;
    _swipeIcon = [UIImageView new];
    _swipeIcon.contentMode = UIViewContentModeCenter;
    _swipeIcon.tintColor = UIColor.whiteColor;
    _swipeIcon.userInteractionEnabled = NO;
    _swipeIcon.isAccessibilityElement = NO;
    [_swipeBackdrop addSubview:_swipeIcon];
    [self insertSubview:_swipeBackdrop atIndex:0];
}
- (void)applySwipeTransforms:(CGFloat)dx {
    CGAffineTransform shift = dx > 0.01 ? CGAffineTransformMakeTranslation(dx, 0) : CGAffineTransformIdentity;
    self.contentView.transform = shift;
    for (UIView *sub in self.subviews) {
        if (sub == self.contentView || sub == _swipeBackdrop || sub == self.backgroundView || sub == self.selectedBackgroundView) continue;
        sub.transform = shift;
    }
}
- (void)layoutSwipeBackdrop:(CGFloat)dx {
    if (!_swipeBackdrop) return;
    if (self.subviews.firstObject != _swipeBackdrop) [self sendSubviewToBack:_swipeBackdrop];
    CGFloat h = self.bounds.size.height;
    CGFloat w = MAX(0, dx);
    _swipeBackdrop.frame = CGRectMake(0, 0, w, h);
    CGFloat iconSide = 26;
    CGFloat iconX = w >= 64 ? (MIN(w, 88) - iconSide) * 0.5 : MAX(6, (w - iconSide) * 0.5);
    _swipeIcon.frame = CGRectMake(iconX, (h - iconSide) * 0.5, iconSide, iconSide);
    _swipeIcon.alpha = MIN(1, w / 36.0);
}
- (void)applySwipeOffset:(CGFloat)dx {
    _swipeOffset = MAX(0, dx);
    self.clipsToBounds = _swipeOffset > 0.01;
    [self applySwipeTransforms:_swipeOffset];
    [self layoutSwipeBackdrop:_swipeOffset];
}
- (UIColor *)swipeActionColor {
    if (_swipeAction == SGRPlayerQueueSwipeActionRemove) {
        return [UIColor colorWithRed:1.0 green:59.0 / 255.0 blue:48.0 / 255.0 alpha:1.0];
    }
    return [UIColor colorWithRed:29.0 / 255.0 green:185.0 / 255.0 blue:84.0 / 255.0 alpha:1.0];
}
- (void)resetSwipeAnimated:(BOOL)animated {
    _swipeArmed = NO;
    if (!animated) {
        [self applySwipeOffset:0];
        _swipeBackdrop.hidden = YES;
        return;
    }
    [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.4
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ [self applySwipeOffset:0]; }
                     completion:^(BOOL finished) {
        if (self->_swipeOffset <= 0.01) {
            self->_swipeBackdrop.hidden = YES;
            self.clipsToBounds = NO;
        }
    }];
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (gesture != _swipePan) return [super gestureRecognizerShouldBegin:gesture];
    if (!self.swipeEnabled || !SGFlag(SGRKeyPlayerQueueSwipe, YES)) return NO;
    CGPoint loc = [_swipePan locationInView:self];
    // Leave the trailing reorder grip alone.
    if (self.showsReorderControl && loc.x > self.bounds.size.width - 56) return NO;
    CGPoint vel = [_swipePan velocityInView:self];
    return vel.x > 0 && fabs(vel.x) > fabs(vel.y) * 1.25;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    if (gesture == _swipePan) return NO;
    return NO;
}
- (void)handleSwipePan:(UIPanGestureRecognizer *)pan {
    CGFloat width = self.bounds.size.width;
    CGFloat threshold = MIN(108, MAX(72, width * 0.24));
    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            _swipeAction = SGInt(SGRKeyPlayerQueueSwipeAction, SGRPlayerQueueSwipeActionRemove) == SGRPlayerQueueSwipeActionAdd
                ? SGRPlayerQueueSwipeActionAdd : SGRPlayerQueueSwipeActionRemove;
            _swipeArmed = NO;
            [self ensureSwipeViews];
            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
            NSString *symbol = _swipeAction == SGRPlayerQueueSwipeActionRemove ? @"trash.fill" : @"text.badge.plus";
            _swipeIcon.image = [UIImage systemImageNamed:symbol withConfiguration:cfg];
            _swipeBackdrop.backgroundColor = [self swipeActionColor];
            _swipeBackdrop.hidden = NO;
            [self layoutSwipeBackdrop:0];
            _swipeHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            [_swipeHaptic prepare];
            break;
        }
        case UIGestureRecognizerStateChanged: {
            CGFloat dx = MAX(0, [pan translationInView:self].x);
            if (dx > width) dx = width;
            [self applySwipeOffset:dx];
            BOOL armed = dx >= threshold;
            if (armed != _swipeArmed) {
                _swipeArmed = armed;
                if (armed) {
                    [_swipeHaptic impactOccurred];
                    [_swipeHaptic prepare];
                }
                [UIView animateWithDuration:0.16 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
                    self->_swipeIcon.transform = armed ? CGAffineTransformMakeScale(1.18, 1.18) : CGAffineTransformIdentity;
                } completion:^(BOOL finished) {
                    if (armed) {
                        [UIView animateWithDuration:0.14 animations:^{
                            self->_swipeIcon.transform = CGAffineTransformIdentity;
                        }];
                    }
                }];
            }
            break;
        }
        case UIGestureRecognizerStateEnded: {
            CGFloat dx = MAX(0, [pan translationInView:self].x);
            CGFloat vx = [pan velocityInView:self].x;
            BOOL triggered = dx >= threshold || (dx > 40 && vx > 700);
            if (!triggered) {
                [self resetSwipeAnimated:YES];
                _swipeHaptic = nil;
                return;
            }
            if (!_swipeArmed) [_swipeHaptic impactOccurred];
            _swipeHaptic = nil;
            SGRPlayerQueueSwipeActionKind action = _swipeAction;
            void (^handler)(SGRQueueTrackCell *, SGRPlayerQueueSwipeActionKind) = self.onSwipeAction;
            if (action == SGRPlayerQueueSwipeActionRemove) {
                [UIView animateWithDuration:0.20 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
                    self->_swipeBackdrop.backgroundColor = [self swipeActionColor];
                    [self applySwipeOffset:width];
                } completion:^(BOOL finished) {
                    if (handler) handler(self, action);
                }];
            } else {
                [self resetSwipeAnimated:YES];
                if (handler) handler(self, action);
            }
            break;
        }
        default:
            _swipeHaptic = nil;
            [self resetSwipeAnimated:YES];
            break;
    }
}
- (UILayoutGuide *)artGuide {
    UIView *parent = self.contentView;
    if ([parent isKindOfClass:UIListContentView.class]) return ((UIListContentView *)parent).imageLayoutGuide;
    for (UIView *v in parent.subviews) if ([v isKindOfClass:UIListContentView.class]) return ((UIListContentView *)v).imageLayoutGuide;
    return nil;
}
- (void)updateBars {
    SPTPlayerTrack *row = self.currentOccurrence;
    if (!row || !SGRPlayingBarsEnabled()) { SGRWithdrawBars(self); return; }
    SPTPlayerTrack *playing = SGPlayerState().track;
    NSString *uid = queueValue(row, @"UID"), *playingUID = queueValue(playing, @"UID");
    NSString *uri = SGURIString(row.URI);
    BOOL hasUID = [uid isKindOfClass:NSString.class] && uid.length;
    BOOL playingHasUID = [playingUID isKindOfClass:NSString.class] && playingUID.length;
    if (!uri.length || ![uri isEqualToString:SGURIString(playing.URI)] ||
        hasUID != playingHasUID || (hasUID && ![uid isEqualToString:playingUID])) {
        SGRWithdrawBars(self);
        return;
    }
    UIView *parent = self.contentView;
    UILayoutGuide *guide = self.artGuide;
    SGRMountBars(self, guide.owningView ? parent : nil, [guide.owningView convertRect:guide.layoutFrame toView:parent],
                 SGRRadiusThumb, kCACornerCurveContinuous, NO, nil, nil);
}
- (void)layoutSubviews {
    BOOL swiping = _swipeOffset > 0.01;
    if (swiping) [self applySwipeTransforms:0];
    [super layoutSubviews];
    if (swiping) {
        [self applySwipeTransforms:_swipeOffset];
        [self layoutSwipeBackdrop:_swipeOffset];
    }
    [self updateBars];
    if (self.motionSheet && [SGRExtraCovers() watch:self]) [self.motionSheet bindMotionCell:self];
}
- (void)prepareForReuse {
    [self resetSwipeAnimated:NO];
    self.swipeEnabled = NO;
    self.onSwipeAction = nil;
    self.motionSheet = nil;
    [SGRExtraCovers() forget:self];
    SGRForgetBarsRow(self, SGRBarsQueue);
    self.currentOccurrence = nil;
    [super prepareForReuse];
}
@end
