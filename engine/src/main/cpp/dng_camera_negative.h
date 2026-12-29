#pragma once
// A DNG SDK negative that keeps the noise below black, for RawBoy Camera's raws re-saved as lossy JPEG XL.
//
// The SDK's linearisation clips at the black level by default. That loses the noise below it, which lifts and tints the deepest
// shadows (the camera opens its own raws with that noise kept, BlackFix::pedestal). With preserved black levels the SDK stores a
// black above zero in the re-saved file, and reads it back the same way. For other readers that takes the stored curve in a
// LinearizationTable (curveToLinearizationTable in dng_transcode.cpp).
#include "dng_auto_ptr.h"
#include "dng_exceptions.h"
#include "dng_host.h"
#include "dng_negative.h"

namespace rawboy {

class CameraNegative : public dng_negative {
public:
    static dng_negative* make(dng_host& host) {
        AutoPtr<CameraNegative> result(new CameraNegative(host));
        result->Initialize();
        return result.Release();
    }

    bool SupportsPreservedBlackLevels(dng_host& /* host */) override { return true; }

private:
    explicit CameraNegative(dng_host& host) : dng_negative(host) {}
};

}  // namespace rawboy
