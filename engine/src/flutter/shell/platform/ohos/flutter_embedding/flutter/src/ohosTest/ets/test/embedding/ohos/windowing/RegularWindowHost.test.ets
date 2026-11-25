/*
 * Copyright (c) 2026 Huawei Device Co., Ltd. All rights reserved.
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE_HW file.
 */

import { describe, expect, it, Level } from '@ohos/hypium';
import window from '@ohos.window';
import UIAbility from '@ohos.app.ability.UIAbility';
import { RegularWindowHost, AbilityHostMode } from
  '../../../../../../main/ets/embedding/ohos/windowing/RegularWindowHost';
import { WindowArchetype, WindowSizeRequest, WindowConstraints } from
  '../../../../../../main/ets/embedding/ohos/windowing/WindowingUtils';
import { WindowHostContext } from
  '../../../../../../main/ets/embedding/ohos/windowing/WindowHostContext';
import { FakeWindow, FakeHostContext, FakeFlutterView, FakeAbility, FakeAbilityContext,
  regularRequest } from './Fakes';
import { FlutterView } from '../../../../../../main/ets/view/FlutterView';
import Any from '../../../../../../main/ets/plugin/common/Any';

class TestRegularHost extends RegularWindowHost {
  constructor(ctx: WindowHostContext, viewId: number,
    mode: AbilityHostMode, ability?: UIAbility) {
    super(ctx, viewId, mode, regularRequest(400, 300, ''), WindowArchetype.REGULAR, ability);
  }

  protected densityPixels(_win: window.Window | undefined): number {
    return 1.0;
  }
}

function constraintsForRegular(minW: number, minH: number, maxW: number, maxH: number): WindowConstraints {
  const c = new WindowConstraints();
  c.hasViewConstraints = true;
  c.viewMinWidth = minW;
  c.viewMinHeight = minH;
  c.viewMaxWidth = maxW;
  c.viewMaxHeight = maxH;
  return c;
}

export default function regularWindowHostTest() {
  describe('RegularWindowHost.constructor', () => {
    it('passes the REGULAR archetype', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestRegularHost(ctx, 1, AbilityHostMode.ADOPTED);
      expect(host.archetype).assertEqual(WindowArchetype.REGULAR);
      expect(host.parentViewId).assertEqual(-1);
    });

    it('exposes the backing ability', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const ability = new FakeAbility() as ESObject as UIAbility;
      const host = new TestRegularHost(ctx, 2, AbilityHostMode.ADOPTED, ability);
      expect(host.getAbility() === (ability as ESObject)).assertTrue();
      expect(new TestRegularHost(ctx, 3, AbilityHostMode.SPAWNED).getAbility()).assertUndefined();
    });
  });

  describe('RegularWindowHost.getInitialRect', () => {
    it('uses the preferred size clamped by the constraints', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestRegularHost(ctx, 4, AbilityHostMode.ADOPTED);
      const preferred = new WindowSizeRequest();
      preferred.hasPreferredViewSize = true;
      preferred.preferredViewWidth = 5000;
      preferred.preferredViewHeight = 4000;
      const rect = host.getInitialRect(preferred, constraintsForRegular(100, 100, 800, 600), undefined);
      // Clamped to max 800x600 at dpr 1, no decor height on a missing window.
      expect(rect.width).assertEqual(800);
      expect(rect.height).assertEqual(600);
      expect(rect.left).assertEqual(0);
    });

    it('sized-to-content uses the min constraints as the client size', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestRegularHost(ctx, 5, AbilityHostMode.ADOPTED);
      (host as Any).request.sizedToContent = true;
      const preferred = new WindowSizeRequest();
      const rect = host.getInitialRect(preferred, constraintsForRegular(200, 120, 800, 600), undefined);
      expect(rect.width).assertEqual(200);
      expect(rect.height).assertEqual(120);
    });

    it('returns a zero rect for an empty client size', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestRegularHost(ctx, 6, AbilityHostMode.ADOPTED);
      const preferred = new WindowSizeRequest();
      const rect = host.getInitialRect(preferred, new WindowConstraints(), undefined);
      expect(rect.width).assertEqual(0);
      expect(rect.height).assertEqual(0);
    });
  });

  describe('RegularWindowHost.applyPreferredSize', () => {
    it('resizes the window to the preferred size', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const win = new FakeWindow();
      const host = new TestRegularHost(ctx, 7, AbilityHostMode.ADOPTED);
      host.setWindow(win as ESObject as window.Window);
      (host as Any).applyPreferredSize();
      expect(win.resizeCalls.length).assertEqual(1);
      expect(win.resizeCalls[0][0]).assertEqual(400);
      expect(win.resizeCalls[0][1]).assertEqual(300);
    });

    it('skips sized-to-content hosts and empty preferred sizes', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const win = new FakeWindow();
      const host = new TestRegularHost(ctx, 8, AbilityHostMode.ADOPTED);
      host.setWindow(win as ESObject as window.Window);
      (host as Any).request.sizedToContent = true;
      (host as Any).applyPreferredSize();
      expect(win.resizeCalls.length).assertEqual(0);
      const host2 = new TestRegularHost(ctx, 9, AbilityHostMode.ADOPTED);
      const win2 = new FakeWindow();
      host2.setWindow(win2 as ESObject as window.Window);
      (host2 as Any).request.preferredSize.hasPreferredViewSize = false;
      (host2 as Any).applyPreferredSize();
      expect(win2.resizeCalls.length).assertEqual(0);
    });
  });

  describe('RegularWindowHost.setWindowTitle', () => {
    it('sets the title on the OS window', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const win = new FakeWindow();
      const host = new TestRegularHost(ctx, 10, AbilityHostMode.ADOPTED);
      host.setWindow(win as ESObject as window.Window);
      host.setWindowTitle('regular-title');
      expect(win.titles.length).assertEqual(1);
      expect(win.titles[0]).assertEqual('regular-title');
    });

    it('is a no-op without a window', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestRegularHost(ctx, 11, AbilityHostMode.ADOPTED);
      let threw = false;
      try {
        host.setWindowTitle('no-window');
      } catch (e) {
        threw = true;
      }
      // The null-window guard returns before touching any window. A window
      // registered after the fact must not receive the stale title, which
      // proves the call neither pushed nor buffered anything.
      const win = new FakeWindow();
      host.setWindow(win as ESObject as window.Window);
      expect(win.titles.length).assertEqual(0);
      expect(threw).assertEqual(false);
    });
  });

  describe('RegularWindowHost.closeHost', () => {
    it('SPAWNED terminates the backing ability; the cascade parent is spared',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const ability = new FakeAbility();
        const abilityContext = new FakeAbilityContext();
        (ability as Any).context = abilityContext;
        const host = new TestRegularHost(ctx, 12, AbilityHostMode.SPAWNED,
          ability as ESObject as UIAbility);
        host.setAbility(ability as ESObject as UIAbility);
        (host as Any).closeHost();
        await new Promise<void>((resolve: Function) => setTimeout(resolve, 0));
        expect(abilityContext.terminateCount).assertEqual(1);
        // Cascade close with THIS host as the parent: not terminated.
        const host2 = new TestRegularHost(ctx, 13, AbilityHostMode.SPAWNED,
          ability as ESObject as UIAbility);
        host2.setAbility(ability as ESObject as UIAbility);
        host2.closeForCascade(ability as ESObject as UIAbility);
        await new Promise<void>((resolve: Function) => setTimeout(resolve, 0));
        expect(abilityContext.terminateCount).assertEqual(1);
        // Cascade close with a DIFFERENT parent: terminated.
        const otherAbility = new FakeAbility();
        const otherContext = new FakeAbilityContext();
        (otherAbility as Any).context = otherContext;
        const host3 = new TestRegularHost(ctx, 14, AbilityHostMode.SPAWNED,
          ability as ESObject as UIAbility);
        host3.setAbility(ability as ESObject as UIAbility);
        host3.closeForCascade(otherAbility as ESObject as UIAbility);
        await new Promise<void>((resolve: Function) => setTimeout(resolve, 0));
        expect(abilityContext.terminateCount).assertEqual(2);
        done();
      });

    it('terminate failures are contained', Level.LEVEL0, async (done: Function) => {
      const ctx = new FakeHostContext();
      const ability = new FakeAbility();
      const abilityContext = new FakeAbilityContext();
      abilityContext.rejectTerminate = true;
      (ability as Any).context = abilityContext;
      const host = new TestRegularHost(ctx, 15, AbilityHostMode.SPAWNED,
        ability as ESObject as UIAbility);
      host.setAbility(ability as ESObject as UIAbility);
      let threw = false;
      try {
        (host as Any).closeHost();
      } catch (e) {
        threw = true;
      }
      await new Promise<void>((resolve: Function) => setTimeout(resolve, 0));
      expect(threw).assertEqual(false);
      expect(abilityContext.terminateCount).assertEqual(1);
      done();
    });

    it('ADOPTED close is a no-op (the window belongs to the ability)', Level.LEVEL0, async (done: Function) => {
      const ctx = new FakeHostContext();
      const ability = new FakeAbility();
      const abilityContext = new FakeAbilityContext();
      (ability as Any).context = abilityContext;
      const host = new TestRegularHost(ctx, 16, AbilityHostMode.ADOPTED,
        ability as ESObject as UIAbility);
      host.setAbility(ability as ESObject as UIAbility);
      let threw = false;
      try {
        (host as Any).closeHost();
      } catch (e) {
        threw = true;
      }
      await new Promise<void>((resolve: Function) => setTimeout(resolve, 0));
      // ADOPTED hosts must never terminate the backing EntryAbility; a
      // broken mode gate would show up as a terminateSelf here.
      expect(abilityContext.terminateCount).assertEqual(0);
      expect(threw).assertEqual(false);
      done();
    });
  });

  describe('RegularWindowHost.detach', () => {
    it('destroy detaches the view and drops bookkeeping', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const fv = new FakeFlutterView();
      fv.attached = true;
      const host = new TestRegularHost(ctx, 17, AbilityHostMode.ADOPTED);
      host.setFlutterView(fv as ESObject as FlutterView);
      host.destroy();
      expect(fv.detachCalls).assertEqual(1);
      expect(ctx.deletedViews.length).assertEqual(1);
      expect(ctx.deletedViews[0]).assertEqual('17');
      expect(ctx.removedHosts.length).assertEqual(1);
    });
  });
}
