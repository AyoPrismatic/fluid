# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## ayoprismatic/fluid 1.0.1 (unpublished)

- Reduced the time spent updating many effects that read the same source. The public API and effect order are unchanged.

## ayoprismatic/fluid 1.0.0

Fork of `ffrostfall/fluid@0.6.5` (8ac9cfd). Same public API. Every fix has a test in `test/spec.luau`
(`lune run test/spec`, also with `DEV=1`). The upstream suite passes completely (2 of its 125 cases failed before). Not
tested in Studio.

### Changed

- `_G.__DEV__` is on in Studio and off in live games by default. It was the other way around, so live games paid for the
  debugging checks, and effects that yield are reported in Studio now.

### Fixed: reactive graph

- Effects that read `for_keys`, `for_values`, `switch_delay` or a derive that writes a source missed updates.
- Derives that were read while unchanged, or failed at the first read, were not tracked. Random graphs of derives and
  effects now always agree with plain functions (1000 in the spec).
- A `cleanup` that throws broke every later write, the deferred queue and `destroy()`. It is reported, the rest goes on.
- An error in a step ended all animation for good.
- Derives that an effect no longer needs ran anyway, often with a nil. What a derive reads inside was a dependency of its
  reader.
- Writes to the own dependency in `untrack()` or a deferred effect were lost. An error in `untrack()` turned tracking off,
  and lost its trace.
- Destroyed effects, springs, lerps and asyncs could run or start again. Delayed removals end with their parent.
- An `async` could not destroy its own scope. Cancelled asyncs and nested roots stayed in memory.
- `root` returned only its first value. Errors after `destroy()` in a root or an effect were lost.
- A derive that reads itself returned nil in development mode.
- Error messages with a colon and a number were cut.

### Fixed: instances and animation

- Springs with a damping above 1 moved wrongly, and springs moving downwards stopped at their target.
- A `lerp` with a duration of 0 never ended.
- Children that came back after a nil were not shown. A child that moved to another container was removed from it.
- `for_keys` and `for_values` made entries with the value `false` again each time. Transforms that fail left live effects.
- `show` with `false` as the second option returned nil.
- `tags` removed tags that another binding wanted, or that were there before.
- An interval that stopped in its own step made the next one skip that frame. In development mode, an interval that fails
  warns once per 10 seconds.
- Types: `ImageHandleAdornment`, `SphereHandleAdornment`, the callbacks of `show_delay`.

### Faster (medians of offline Lune runs against 0.6.5)

- Reading a source -29%, a clean derive -68%. Writing a source nobody reads -41%.
- 1 source with 100 effects -30%, a chain of 50 derives -18%, `for_values` -25 to -34%.
- Creating and destroying 500 labels -25 to -28%, 200 moving springs -21 to -25%.

### Not changed

- Static properties and children are set with `task.defer`, so they are missing right after `create`, and overwrite
  what was set in between.
- `interval` skips an exact period and drops the rest of a period. An upstream test wants that.
- `action` ignores its priority. Colors are animated with Oklab formulas for linear light on encoded colors.
- Reads of a derive after its scope was destroyed return the last value.

## 0.6.5

### Changed

- Add PyramidHandleAdornment, StyleQuery, Path2D, UIShadow, VideoDisplay
- fluid.read now works with intersections
- Improve PropertiesFor

### Fixes

- Fix no_yield causing a C call stack overflow hopefully
- Replace `class` tag with `extern` internally for PropertiesFor

## 0.6.4

### Fixes

- Fix a memory leak with `destroy_owned`

## 0.6.3

- Fix spring pack_type

## 0.6.2

### Fixes

- Clamp colors for lerp by @ffrostfall
- Clamp colors for spring by @alicesaidhi
- Use CastIntoValue\<T\> for types by @alicesaidhi

## 0.6.1

### Fixes

- Fix switch_delay no longer working after case evaluates to nil by @alicesaidhi in #43
- Fix new child binding logic not properly deleting instances when nil is received by @Stenimated in #42
- Fix CI styling

## 0.6.0

### Added

- Add no_yield check in developer mode to `interval` and reactive scopes besides `async` by @stenimated in #29
- Internally group nodes in developer mode for better inspection by @alicesaidhi in #32
- Add `fluid.changed` for detecting changes by @alicesaidhi in #33
- Add `fluid.show_delay` and `fluid.switch_delay` by @alicesaidhi in #27.
- Add support for delaying destruction for `fluid.for_values` and `fluid.for_keys` on a per value level by @alicesaidhi in #27.
- Add delta time to `interval` callback @stenimated in #24
- Make reactive children effects recursive

### Changed

- Use oklab color blending for `lerp` by @alicesaidhi in #34
- Remove `interval` default `60` hz paramater @stenimated in #24

### Fixes

- Fix deferred nodes, now deferring using `task.defer`
- Fix spring sleeping and spring types by @stenimated in #24
- Fix `interval` cleanup by @stenimated in #25

### Removed

- Remove last remaining code handling delayed nodes

## 0.5.0

### Added

- Add number springs by @alicesaidhi in #14
- Add switch by @alicesaidhi in #17
- Add controls for spring by @alicesaidhi in #19
- Allow `cleanup` to disconnect connections, instances and objects with a destroy function by @alicesaidhi in #18
- Implement rbxm build workflow by @alicesaidhi in #21

### Changed

- Add spring sleeping by @alicesaidhi in #22

### Fixes

- Fix source type by @alicesaidhi in #15
- Fix for_values by @dipsplitter in #16
- Adjust type for show and allow static values for show by @alicesaidhi in #20

## 0.4.0

### Added

- Add `fluid.bind` by @alicesaidhi in #12
- Add `deferred` by @alicesaidhi in #13

## 0.3.2

### Changed

- Exported `GetProperties` type

## 0.3.1

### Fixes

- Exported `Action` type

## 0.3.0

### Added

- Added `fluid.show` utility

### Fixes

- Fixed resource leak where singular reactive children were not destroyed
- Exported `fluid.read`

## 0.2.0

### Added

- Added `fluid.tags` utility which applies tags based off reactive values (#7)
- Added `fluid.lerp` (#9)
- Added `fluid.spring`
- Added `fluid.for_keys` (#3)
- Added `fluid.provide_scheduler`
- Added a delayed destruction parameter to `for_keys` and `for_values`

### Changed

- Improved the type signature of `fluid.create` (#10, #4)
- `fluid.for_values` now caches values (#3)
- Improved `fluid.read` type

## 0.1.0

### Added

- Initial release

## 0.0.0-D

### Fixed

- Authenticating releases

## 0.0.0-C

### Fixed

- Authenticating Wally

## 0.0.0-B

### Fixed

- Fixed release deployments?

## 0.0.0-A

### Added

- Initial commit.
