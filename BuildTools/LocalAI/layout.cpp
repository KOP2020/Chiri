// PP-DocLayoutV4 adapter. A frame is exactly 800 x 800 RGBA bytes. One line
// of JSON per frame keeps PDF text and rendered pages off disk.
#include <onnxruntime_cxx_api.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <exception>
#include <stdexcept>
#include <unistd.h>
#include <vector>

namespace {
constexpr int side = 800;
constexpr int pixels = side * side;
constexpr int queries = 300;

struct Region {
    int64_t index;
    int label;
    float score;
    float left = side, top = side, right = 0, bottom = 0;
    float rank = 0;

    float area() const { return (right - left) * (bottom - top); }

    bool duplicate(const Region &other) const {
        const float w = std::min(right, other.right) - std::max(left, other.left);
        const float h = std::min(bottom, other.bottom) - std::max(top, other.top);
        if (w <= 0 || h <= 0) return false;
        const float smaller = std::min(area(), other.area());
        const float larger = std::max(area(), other.area());
        // Only suppress a different class for near-identical boxes. Nested
        // formulae and captions are useful even inside a larger text region.
        return w * h > larger * .84f || (label == other.label && w * h > smaller * .91f);
    }
};

template <typename T>
const T *checked(const Ort::Value &value, std::vector<int64_t> shape) {
    auto info = value.GetTensorTypeAndShapeInfo();
    if (info.GetShape() != shape || info.GetElementType() != Ort::TypeToTensorType<T>::type)
        throw std::runtime_error("unexpected output");
    return value.GetTensorData<T>();
}

std::vector<Region> regions(const std::vector<Ort::Value> &output) {
    const auto boxes = checked<float>(output[0], {queries, 10});
    const int count = std::clamp(checked<int32_t>(output[1], {1})[0], 0, queries);
    const auto indices = checked<int64_t>(output[2], {1, queries});
    const auto before = checked<float>(output[3], {1, queries, queries});
    const auto next = checked<float>(output[4], {1, queries, queries});
    std::vector<Region> result;
    for (int i = 0; i < count; ++i) {
        const float *row = boxes + i * 10;
        if (!std::all_of(row, row + 10, [](float f) { return std::isfinite(f); })) continue;
        if (row[0] < 0 || row[0] >= 25 || row[1] < .45f || indices[i] < 0 || indices[i] >= queries) continue;
        Region r{indices[i], int(row[0]), row[1]};
        for (int j = 2; j < 10; j += 2) {
            const float x = std::clamp(row[j], 0.f, float(side));
            const float y = std::clamp(row[j + 1], 0.f, float(side));
            r.left = std::min(r.left, x);
            r.top = std::min(r.top, y);
            r.right = std::max(r.right, x);
            r.bottom = std::max(r.bottom, y);
        }
        if (r.area() < 3) continue;
        if (std::none_of(result.begin(), result.end(), [&](const Region &other) {
                return other.index == r.index || r.duplicate(other);
            })) result.push_back(r);
    }

    // Rank by the expected number of predecessors. Unlike sorting by the
    // pairwise predictions themselves this remains transitive in a cycle.
    for (auto &r : result) {
        for (const auto &p : result) {
            if (p.index == r.index) continue;
            const int a = int(p.index * queries + r.index);
            const int b = int(r.index * queries + p.index);
            const float edge = before[a] + std::max(next[a], 0.f) - std::max(next[b], 0.f);
            r.rank += std::isfinite(edge) ? 1.f / (1.f + std::exp(-edge)) : .5f;
        }
    }
    std::stable_sort(result.begin(), result.end(), [](const auto &a, const auto &b) {
        if (a.rank != b.rank) return a.rank < b.rank;
        return a.top == b.top ? a.left < b.left : a.top < b.top;
    });
    return result;
}

void run(const char *model) {
    Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "paper-layout");
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(4);
    options.SetInterOpNumThreads(1);
    options.AddConfigEntry("session.intra_op.allow_spinning", "0");
    options.AddConfigEntry("session.inter_op.allow_spinning", "0");
    Ort::Session session(env, model, options);
    std::vector<uint8_t> rgba(pixels * 4);
    std::vector<float> image(pixels * 3);
    const int64_t dimensions[] = {1, 2};
    const int64_t imageDimensions[] = {1, 3, side, side};
    float size[] = {side, side}, scale[] = {1, 1};
    const char *inputs[] = {"im_shape", "image", "scale_factor"};
    const char *outputs[] = {"fetch_name_0", "fetch_name_1", "fetch_name_2", "fetch_name_3", "fetch_name_4"};
    auto cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    Ort::Value values[] = {
        Ort::Value::CreateTensor(cpu, size, 2, dimensions, 2),
        Ort::Value::CreateTensor(cpu, image.data(), image.size(), imageDimensions, 4),
        Ort::Value::CreateTensor(cpu, scale, 2, dimensions, 2)
    };
    while (std::fread(rgba.data(), 1, rgba.size(), stdin) == rgba.size()) {
        alarm(60);
        for (int i = 0; i < pixels; ++i)
            for (int c = 0; c < 3; ++c)
                image[c * pixels + i] = rgba[4 * i + c] / 255.f;
        auto found = regions(session.Run(Ort::RunOptions{nullptr}, inputs, values, 3, outputs, 5));
        std::putchar('[');
        for (size_t i = 0; i < found.size(); ++i) {
            const auto &r = found[i];
            std::printf("%s[%d,%.3f,%.3f,%.3f,%.3f]", i ? "," : "", r.label, r.left, r.top, r.right, r.bottom);
        }
        std::puts("]");
        std::fflush(stdout);
        alarm(0);
    }
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    try {
        alarm(60);
        run(argv[1]);
        return 0;
    } catch (const std::exception &) {
        return 1;
    }
}
