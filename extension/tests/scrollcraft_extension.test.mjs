// File: extension/tests/scrollcraft_extension.test.mjs
// Unit tests for ScrollCraft Chromium extension math, wheel heuristics, transforms, settings merging,
// and hostname exclusion rules, executed with Node's built-in test runner (`node --test`).

import assert from "node:assert/strict";
import { describe, it } from "node:test";
import math from "../src/math.js";

describe("ScrollCraft Chromium Math Tests", () => {
  it("keeps velocity zero inside radial deadzone", () => {
    const v = math.computeVelocity({
      dx: 6,
      dy: -8,
      deadzone: 14,
      speedMultiplier: 1.0,
      exponent: 1.65,
      verticalOnly: false,
    });
    assert.deepEqual(v, { vx: 0, vy: 0, direction: "idle" });
  });

  it("scales auto-scroll velocity progressively with distance and enforces per-axis threshold", () => {
    const near = math.computeVelocity({
      dx: 4,
      dy: 30,
      deadzone: 14,
      speedMultiplier: 1.0,
      exponent: 1.65,
      verticalOnly: false,
    });
    const far = math.computeVelocity({
      dx: 4,
      dy: 180,
      deadzone: 14,
      speedMultiplier: 1.0,
      exponent: 1.65,
      verticalOnly: false,
    });

    // Small lateral jitter (4 px <= axis threshold) snaps to pure vertical motion.
    assert.equal(near.vx, 0);
    assert.ok(near.vy > 0);
    assert.equal(near.direction, "down");
    assert.ok(far.vy > near.vy * 4);
  });

  it("suppresses horizontal velocity when verticalOnly is enabled", () => {
    const v = math.computeVelocity({
      dx: 250,
      dy: -60,
      deadzone: 14,
      speedMultiplier: 1.0,
      exponent: 1.65,
      verticalOnly: true,
    });
    assert.equal(v.vx, 0);
    assert.ok(v.vy < 0);
    assert.equal(v.direction, "up");
  });

  it("classifies discrete notched mouse wheels vs continuous trackpad streams", () => {
    const classifier = math.createWheelClassifier();

    // Windows/Linux notched mouse detent (120 px)
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 120, deltaMode: 0, timestampMs: 1000 }),
      "mouse"
    );

    // Line-mode mouse wheel
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 3, deltaMode: 1, timestampMs: 1050 }),
      "mouse"
    );

    // Isolated or slower integer small events from a mouse wheel remain mouse
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 16, deltaMode: 0, timestampMs: 1120 }),
      "mouse"
    );
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 20, deltaMode: 0, timestampMs: 1140 }),
      "mouse"
    );

    // Zoomed/fractional mouse wheel ticks (e.g. 110% browser zoom or DPI scaling) stay mouse
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 109.09, deltaMode: 0, timestampMs: 1260 }),
      "mouse"
    );
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 12.5, deltaMode: 0, timestampMs: 1380 }),
      "mouse"
    );

    // Sustained 60 Hz trackpad stream (3 rapid <= 22ms small frames) switches to trackpad
    classifier.reset();
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 8, deltaMode: 0, timestampMs: 2500 }),
      "mouse"
    );
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 10, deltaMode: 0, timestampMs: 2516 }),
      "mouse"
    );
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 12, deltaMode: 0, timestampMs: 2532 }),
      "trackpad"
    );
    // High-velocity flick passing through 100/120 px AND slow 150-250ms inertia tail stay trackpad
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 100, deltaMode: 0, timestampMs: 2548 }),
      "trackpad"
    );
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 120, deltaMode: 0, timestampMs: 2564 }),
      "trackpad"
    );
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 6, deltaMode: 0, timestampMs: 2740 }),
      "trackpad"
    );
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 2, deltaMode: 0, timestampMs: 2980 }),
      "trackpad"
    );
    // Janky 80ms frame with coalesced 120px delta mid-drag still stays trackpad
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 120, deltaMode: 0, timestampMs: 3060 }),
      "trackpad"
    );
    // After pausing (> 320ms) and rolling an external mouse wheel, switches cleanly back to mouse
    assert.equal(
      classifier.classify({ deltaX: 0, deltaY: 120, deltaMode: 0, timestampMs: 3500 }),
      "mouse"
    );

    // Dual-axis horizontal + vertical gesture classifies as trackpad, while Shift+Wheel stays mouse
    classifier.reset();
    assert.equal(
      classifier.classify({ deltaX: -120, deltaY: 0, deltaMode: 0, timestampMs: 2800, shiftKey: true }),
      "mouse"
    );
    assert.equal(
      classifier.classify({ deltaX: -8, deltaY: 14, deltaMode: 0, timestampMs: 3000 }),
      "trackpad"
    );

    // Pure axis-locked horizontal trackpad swipe classifies immediately on Frame 0 (even fast > 45 px)
    classifier.reset();
    const h0 = classifier.classifySample({ deltaX: -2, deltaY: 0, deltaMode: 0, timestampMs: 4000 });
    assert.equal(h0.source, "trackpad");
    assert.equal(h0.gestureAxis, "horizontal");
    const h1 = classifier.classifySample({ deltaX: -56, deltaY: 0, deltaMode: 0, timestampMs: 4016 });
    assert.equal(h1.source, "trackpad");
    assert.equal(h1.gestureAxis, "horizontal");

    // Switching straight from vertical scroll to horizontal scroll within < 320 ms updates gestureAxis cleanly
    classifier.reset();
    assert.equal(
      classifier.classifySample({ deltaX: 0, deltaY: 60, deltaMode: 0, timestampMs: 5000 }).gestureAxis,
      "vertical"
    );
    const switchedH = classifier.classifySample({
      deltaX: 16,
      deltaY: 0,
      deltaMode: 0,
      timestampMs: 5120,
    });
    assert.equal(switchedH.source, "trackpad");
    assert.equal(switchedH.gestureAxis, "horizontal");
  });

  it("locks horizontal 2-finger swipes even with initial or mid-swipe diagonal wobble", () => {
    const classifier = math.createWheelClassifier();
    const flipVertProfile = {
      flipVertical: true,
      flipHorizontal: false,
      speedMultiplier: 1.0,
      smoothScrolling: false,
    };

    // Simulate a 2-finger left swipe starting with tiny vertical jitter (-1, 1), establishing left, then wobbling
    const swipeFrames = [
      { deltaX: -1, deltaY: 1, deltaMode: 0, timestampMs: 1000 },
      { deltaX: -6, deltaY: 1, deltaMode: 0, timestampMs: 1016 },
      { deltaX: -18, deltaY: 0, deltaMode: 0, timestampMs: 1032 },
      { deltaX: -3, deltaY: 4, deltaMode: 0, timestampMs: 1048 },
    ];

    for (const frame of swipeFrames) {
      const { gestureAxis } = classifier.classifySample(frame);
      const tx = math.transformWheelDelta({
        ...frame,
        profile: flipVertProfile,
        gestureAxis,
      });
      assert.equal(tx.active, false);
    }
  });

  it("transforms wheel deltas cleanly and skips untouched profiles", () => {
    const untouched = math.transformWheelDelta({
      deltaX: 10,
      deltaY: 100,
      deltaMode: 0,
      profile: {
        flipVertical: false,
        flipHorizontal: false,
        speedMultiplier: 1.0,
        smoothScrolling: false,
      },
    });
    assert.equal(untouched.active, false);
    assert.equal(
      math.profileHasOverrides({
        flipVertical: false,
        flipHorizontal: false,
        speedMultiplier: 1.0,
        smoothScrolling: false,
      }),
      false
    );
    assert.equal(
      math.profileHasOverrides({
        flipVertical: true,
        flipHorizontal: false,
        speedMultiplier: 1.0,
        smoothScrolling: false,
      }),
      true
    );

    // Horizontal-dominant swipe with only vertical flip active stays untouched so Back/Forward swipe works
    const horizSwipePure = math.transformWheelDelta({
      deltaX: -18,
      deltaY: 0,
      deltaMode: 0,
      profile: {
        flipVertical: true,
        flipHorizontal: false,
        speedMultiplier: 1.0,
        smoothScrolling: false,
      },
    });
    assert.equal(horizSwipePure.active, false);

    const horizSwipeWithWobble = math.transformWheelDelta({
      deltaX: -18,
      deltaY: 1,
      deltaMode: 0,
      profile: {
        flipVertical: true,
        flipHorizontal: false,
        speedMultiplier: 1.0,
        smoothScrolling: false,
      },
    });
    assert.equal(horizSwipeWithWobble.active, false);

    // Flipping horizontal direction negates deltaX cleanly when flipHorizontal is enabled
    const flippedHoriz = math.transformWheelDelta({
      deltaX: 24,
      deltaY: 0,
      deltaMode: 0,
      gestureAxis: "horizontal",
      profile: {
        flipVertical: false,
        flipHorizontal: true,
        speedMultiplier: 1.0,
        smoothScrolling: false,
      },
    });
    assert.equal(flippedHoriz.active, true);
    assert.equal(flippedHoriz.dx, -24);
    assert.equal(flippedHoriz.dy, 0);

    const flippedLine = math.transformWheelDelta({
      deltaX: 2,
      deltaY: 3,
      deltaMode: 1,
      lineHeightPx: 40,
      profile: {
        flipVertical: true,
        flipHorizontal: false,
        speedMultiplier: 1.5,
        smoothScrolling: false,
      },
    });
    assert.equal(flippedLine.active, true);
    assert.equal(flippedLine.dx, 120);
    assert.equal(flippedLine.dy, -180);
  });

  it("normalizes excluded domains and matches subdomains without false positives", () => {
    assert.equal(math.normalizeDomain("https://Cad.Onshape.com:443/documents"), "cad.onshape.com");
    assert.equal(math.normalizeDomain("*.Figma.com"), "*.figma.com");

    const rules = ["figma.com", "*.onshape.com"];
    assert.equal(math.isHostnameExcluded("figma.com", rules), true);
    assert.equal(math.isHostnameExcluded("www.figma.com", rules), true);
    assert.equal(math.isHostnameExcluded("cad.onshape.com", rules), true);
    assert.equal(math.isHostnameExcluded("myfigma.com", rules), false);
    assert.equal(math.isHostnameExcluded("example.com", rules), false);
  });

  it("merges partial/invalid settings safely with clamped ranges", () => {
    const merged = math.mergeSettings({
      isEnabled: false,
      deadzoneRadius: 999,
      reticleSize: 2,
      scrollProfiles: {
        trackpad: { flipVertical: true, speedMultiplier: 10 },
      },
      excludedDomains: ["https://Docs.Example.com/test", "docs.example.com"],
    });

    assert.equal(merged.isEnabled, false);
    assert.equal(merged.deadzoneRadius, 40);
    assert.equal(merged.reticleSize, 20);
    assert.equal(merged.scrollProfiles.trackpad.flipVertical, true);
    assert.equal(merged.scrollProfiles.trackpad.speedMultiplier, 4.0);
    assert.equal(merged.scrollProfiles.mouse.smoothScrolling, false);
    assert.deepEqual(merged.excludedDomains, ["docs.example.com"]);

    // Legacy v1 storage without schemaVersion automatically disables old mouse smoothScrolling default
    const migratedV1 = math.mergeSettings({
      scrollProfiles: {
        mouse: { smoothScrolling: true },
      },
    });
    assert.equal(migratedV1.schemaVersion, 2);
    assert.equal(migratedV1.scrollProfiles.mouse.smoothScrolling, false);

    // Explicit v2 user preference preserves mouse smoothScrolling
    const explicitV2 = math.mergeSettings({
      schemaVersion: 2,
      scrollProfiles: {
        mouse: { smoothScrolling: true },
      },
    });
    assert.equal(explicitV2.scrollProfiles.mouse.smoothScrolling, true);
  });
});
