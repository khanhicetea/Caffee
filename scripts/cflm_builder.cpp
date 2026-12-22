// cflm_builder.cpp
// Builds a compact memory-mappable Modified Kneser-Ney 3-gram Language Model (.cflm v1)
// for Caffee's Context Graph Autocorrect engine.
//
// Compile: clang++ -O3 -std=c++20 scripts/cflm_builder.cpp -o /tmp/cflm_builder

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <limits>
#include <sstream>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace {

constexpr uint32_t kCflmVersion = 1;
constexpr uint16_t kUnkId = 0;
constexpr uint16_t kBosId = 1;
constexpr uint16_t kEosId = 2;

constexpr uint8_t kFlagVietnamese = 1 << 0;
constexpr uint8_t kFlagEnglish = 1 << 1;
constexpr uint8_t kFlagProtectedAbbrev = 1 << 2;

struct CflmHeader {
  char magic[4];
  uint32_t version;
  uint32_t vocabCount;
  uint32_t bigramCount;
  uint32_t trigramCount;
  uint32_t stringPoolBytes;
  float probMin;
  float probScale;
  float boMin;
  float boScale;
  float unkLog10P;
  uint32_t reserved[5];
};
static_assert(sizeof(CflmHeader) == 64, "Header must be exactly 64 bytes");

struct UnigramDisk {
  uint32_t bigramStart;
  uint8_t qLogP;
  uint8_t qBackoff;
  uint16_t pad;
};
static_assert(sizeof(UnigramDisk) == 8, "UnigramDisk must be 8 bytes");

struct BigramDisk {
  uint32_t trigramStart;
  uint16_t w1;
  uint8_t qLogP;
  uint8_t qBackoff;
};
static_assert(sizeof(BigramDisk) == 8, "BigramDisk must be 8 bytes");

struct VocabEntry {
  std::string token;
  uint8_t flags = 0;
  uint64_t count = 0;
};

struct BigramRec {
  uint16_t w0;
  uint16_t w1;
  uint32_t count;
  float log10P;
  float log10BO;
  float score;
  bool keep;
};

struct TrigramRec {
  uint16_t w0;
  uint16_t w1;
  uint16_t w2;
  uint32_t count;
  float log10P;
  float score;
};

inline uint64_t pack2(uint16_t a, uint16_t b) {
  return (static_cast<uint64_t>(a) << 16) | static_cast<uint64_t>(b);
}

inline uint64_t pack3(uint16_t a, uint16_t b, uint16_t c) {
  return (static_cast<uint64_t>(a) << 32) | (static_cast<uint64_t>(b) << 16) |
         static_cast<uint64_t>(c);
}

struct Discounts {
  double d1 = 0.75;
  double d2 = 1.25;
  double d3p = 1.75;
};

Discounts computeMknDiscounts(uint64_t n1, uint64_t n2, uint64_t n3, uint64_t n4) {
  Discounts d;
  if (n1 == 0 || n2 == 0) return d;
  double y = static_cast<double>(n1) / static_cast<double>(n1 + 2 * n2);
  d.d1 = 1.0 - 2.0 * y * (static_cast<double>(n2) / static_cast<double>(n1));
  if (n3 > 0) {
    d.d2 = 2.0 - 3.0 * y * (static_cast<double>(n3) / static_cast<double>(n2));
  }
  if (n3 > 0 && n4 > 0) {
    d.d3p = 3.0 - 4.0 * y * (static_cast<double>(n4) / static_cast<double>(n3));
  }
  d.d1 = std::clamp(d.d1, 0.15, 0.95);
  d.d2 = std::clamp(d.d2, 0.45, 1.90);
  d.d3p = std::clamp(d.d3p, 0.75, 2.85);
  return d;
}

inline double discountFor(uint32_t c, const Discounts& d) {
  if (c == 0) return 0.0;
  if (c == 1) return d.d1;
  if (c == 2) return d.d2;
  return d.d3p;
}

inline uint8_t quantize(float value, float minVal, float scale) {
  if (scale <= 0.0f) return 0;
  float f = (value - minVal) / scale;
  if (f <= 0.0f) return 0;
  if (f >= 255.0f) return 255;
  return static_cast<uint8_t>(std::lround(f));
}

void writeZeroPad(std::ofstream& out, size_t alignment) {
  auto pos = static_cast<size_t>(out.tellp());
  size_t rem = pos % alignment;
  if (rem != 0) {
    uint8_t zeros[16] = {0};
    out.write(reinterpret_cast<const char*>(zeros), static_cast<std::streamsize>(alignment - rem));
  }
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 5) {
    std::cerr << "Usage: " << argv[0]
              << " <vocab.tsv> <sentences.txt> <output.cflm> <max_bigrams> [max_trigrams]\n"
              << "  vocab.tsv: token\\tflags (bitmask: 1=VI, 2=EN, 4=PROTECTED)\n"
              << "  sentences.txt: weight\\ttoken1 token2 ...\n";
    return 1;
  }

  const std::string vocabPath = argv[1];
  const std::string corpusPath = argv[2];
  const std::string outPath = argv[3];
  const size_t maxBigrams = static_cast<size_t>(std::stoull(argv[4]));
  const size_t maxTrigrams = argc >= 6 ? static_cast<size_t>(std::stoull(argv[5])) : 450000;

  // 1. Load vocabulary (tokens >= 3 sorted strictly ascending by UTF-8 bytes)
  std::vector<VocabEntry> rawVocab;
  {
    std::ifstream vf(vocabPath);
    if (!vf) {
      std::cerr << "Failed to open vocab: " << vocabPath << "\n";
      return 1;
    }
    std::string line;
    while (std::getline(vf, line)) {
      if (line.empty()) continue;
      auto tab = line.find('\t');
      std::string tok = (tab == std::string::npos) ? line : line.substr(0, tab);
      uint8_t fl = (tab == std::string::npos) ? 0 : static_cast<uint8_t>(std::stoi(line.substr(tab + 1)));
      if (tok.empty() || tok == "<unk>" || tok == "<s>" || tok == "</s>") continue;
      rawVocab.push_back(VocabEntry{std::move(tok), fl, 0});
    }
  }

  // Deduplicate and sort strictly ascending by raw UNSIGNED UTF-8 bytes (matches Swift UTF-8 comparison)
  std::sort(rawVocab.begin(), rawVocab.end(), [](const VocabEntry& a, const VocabEntry& b) {
    const size_t minLen = std::min(a.token.size(), b.token.size());
    const int cmp = std::memcmp(a.token.data(), b.token.data(), minLen);
    return cmp != 0 ? (cmp < 0) : (a.token.size() < b.token.size());
  });
  std::vector<VocabEntry> vocab;
  vocab.reserve(rawVocab.size() + 3);
  vocab.push_back(VocabEntry{"<unk>", 0, 0});
  vocab.push_back(VocabEntry{"<s>", 0, 0});
  vocab.push_back(VocabEntry{"</s>", 0, 0});
  for (auto& e : rawVocab) {
    if (vocab.size() > 3 && vocab.back().token == e.token) {
      vocab.back().flags |= e.flags;
    } else {
      vocab.push_back(std::move(e));
    }
  }

  if (vocab.size() > 65535) {
    std::cerr << "Vocab exceeds UInt16 limit: " << vocab.size() << "\n";
    return 1;
  }

  const size_t V = vocab.size();
  std::unordered_map<std::string, uint16_t> tokenToId;
  tokenToId.reserve(V * 2);
  for (size_t i = 0; i < V; ++i) {
    tokenToId.emplace(vocab[i].token, static_cast<uint16_t>(i));
  }
  std::cerr << "[cflm] Loaded vocab: " << V << " tokens\n";

  // 2. Stream corpus and count 1-grams, 2-grams, 3-grams
  std::vector<uint64_t> unigramCounts(V, 0);
  std::unordered_map<uint64_t, uint32_t> bigramCounts;
  std::unordered_map<uint64_t, uint32_t> trigramCounts;
  bigramCounts.reserve(2500000);
  trigramCounts.reserve(12000000);

  uint64_t totalSentences = 0;
  uint64_t totalTokens = 0;
  {
    std::ifstream cf(corpusPath);
    if (!cf) {
      std::cerr << "Failed to open corpus: " << corpusPath << "\n";
      return 1;
    }
    std::string line;
    std::vector<uint16_t> ids;
    ids.reserve(128);
    while (std::getline(cf, line)) {
      if (line.empty()) continue;
      uint32_t weight = 1;
      size_t pos = 0;
      auto tab = line.find('\t');
      if (tab != std::string::npos) {
        weight = static_cast<uint32_t>(std::max(1, std::atoi(line.substr(0, tab).c_str())));
        pos = tab + 1;
      }
      ids.clear();
      ids.push_back(kBosId);
      ids.push_back(kBosId);

      const size_t n = line.size();
      while (pos < n) {
        while (pos < n && line[pos] == ' ') ++pos;
        if (pos >= n) break;
        size_t end = pos;
        while (end < n && line[end] != ' ') ++end;
        std::string tok = line.substr(pos, end - pos);
        pos = end;
        auto it = tokenToId.find(tok);
        uint16_t id = (it != tokenToId.end()) ? it->second : kUnkId;
        ids.push_back(id);
      }
      if (ids.size() <= 2) continue;
      ids.push_back(kEosId);
      totalSentences++;

      for (size_t i = 2; i < ids.size(); ++i) {
        uint16_t w2 = ids[i];
        uint16_t w1 = ids[i - 1];
        uint16_t w0 = ids[i - 2];

        unigramCounts[w2] += weight;
        totalTokens += weight;

        // Avoid polluting context models with <unk> predictions, but keep <unk> in context
        // broken cleanly (skip n-grams containing <unk> so OOV noise never biases transitions)
        if (w1 != kUnkId && w2 != kUnkId) {
          bigramCounts[pack2(w1, w2)] += weight;
        }
        if (w0 != kUnkId && w1 != kUnkId && w2 != kUnkId) {
          trigramCounts[pack3(w0, w1, w2)] += weight;
        }
      }
      unigramCounts[kBosId] += weight;
    }
  }
  std::cerr << "[cflm] Counted " << totalSentences << " sentences, " << totalTokens
            << " tokens, " << bigramCounts.size() << " raw bigrams, " << trigramCounts.size()
            << " raw trigrams\n";

  // Drop singleton trigrams early (count == 1) AFTER computing n1..n4 discounts to save RAM
  uint64_t biN[5] = {0}, triN[5] = {0};
  for (const auto& kv : bigramCounts) {
    if (kv.second <= 4) biN[kv.second]++;
  }
  for (const auto& kv : trigramCounts) {
    if (kv.second <= 4) triN[kv.second]++;
  }
  Discounts biDisc = computeMknDiscounts(biN[1], biN[2], biN[3], biN[4]);
  Discounts triDisc = computeMknDiscounts(triN[1], triN[2], triN[3], triN[4]);
  std::cerr << "[cflm] Bigram discounts: D1=" << biDisc.d1 << " D2=" << biDisc.d2
            << " D3+=" << biDisc.d3p << "\n";
  std::cerr << "[cflm] Trigram discounts: D1=" << triDisc.d1 << " D2=" << triDisc.d2
            << " D3+=" << triDisc.d3p << "\n";

  // 3. Compute unigram probabilities (interpolated continuation + MLE, smooth floor for every vocab word)
  std::vector<uint32_t> leftContextDiversity(V, 0);
  uint64_t totalUniqueBigrams = 0;
  for (const auto& kv : bigramCounts) {
    uint16_t w1 = static_cast<uint16_t>(kv.first & 0xFFFF);
    leftContextDiversity[w1]++;
    totalUniqueBigrams++;
  }

  uint64_t nonSpecialTokens = 0;
  for (size_t i = 3; i < V; ++i) nonSpecialTokens += unigramCounts[i];

  std::vector<double> p1(V, 1e-7);
  const double smoothFloor = 1e-6;
  double sumP1 = 0.0;
  for (size_t i = 3; i < V; ++i) {
    double pCont = (static_cast<double>(leftContextDiversity[i]) + 0.25) /
                   (static_cast<double>(totalUniqueBigrams) + 0.25 * static_cast<double>(V));
    double pMle = (static_cast<double>(unigramCounts[i]) + 0.5) /
                  (static_cast<double>(nonSpecialTokens) + 0.5 * static_cast<double>(V));
    // Slight floor boost for valid Vietnamese syllables so rare real syllables remain plausible
    double base = 0.65 * pCont + 0.35 * pMle;
    if ((vocab[i].flags & kFlagVietnamese) && base < smoothFloor) {
      base = smoothFloor;
    }
    p1[i] = base;
    sumP1 += base;
  }
  p1[kEosId] = (static_cast<double>(leftContextDiversity[kEosId]) + 1.0) /
               (static_cast<double>(totalUniqueBigrams) + static_cast<double>(V));
  sumP1 += p1[kEosId];
  for (size_t i = 3; i < V; ++i) p1[i] /= sumP1;
  p1[kEosId] /= sumP1;
  p1[kBosId] = 1e-7;
  p1[kUnkId] = 1e-7;

  std::vector<float> uniLog10P(V, -7.0f);
  for (size_t i = 0; i < V; ++i) {
    uniLog10P[i] = static_cast<float>(std::log10(std::max(p1[i], 1e-8)));
  }
  const float unkLog10P = -6.8f;

  // 4. Compute full Interpolated Modified Kneser-Ney Bigram probabilities
  // Group bigrams by w0
  std::vector<std::vector<std::pair<uint16_t, uint32_t>>> biByW0(V);
  for (const auto& kv : bigramCounts) {
    uint16_t w0 = static_cast<uint16_t>(kv.first >> 16);
    uint16_t w1 = static_cast<uint16_t>(kv.first & 0xFFFF);
    biByW0[w0].emplace_back(w1, kv.second);
  }
  bigramCounts.clear();
  bigramCounts.rehash(0);

  std::vector<BigramRec> allBigrams;
  allBigrams.reserve(totalUniqueBigrams);
  std::unordered_map<uint64_t, float> fullBiLog10P;
  fullBiLog10P.reserve(totalUniqueBigrams * 2);

  for (size_t w0 = 0; w0 < V; ++w0) {
    auto& list = biByW0[w0];
    if (list.empty()) continue;
    uint64_t total = 0;
    uint64_t n1 = 0, n2 = 0, n3p = 0;
    for (const auto& [w1, c] : list) {
      total += c;
      if (c == 1) n1++;
      else if (c == 2) n2++;
      else n3p++;
    }
    double lambda =
        (biDisc.d1 * n1 + biDisc.d2 * n2 + biDisc.d3p * n3p) / static_cast<double>(total);
    lambda = std::clamp(lambda, 1e-5, 0.9999);

    for (const auto& [w1, c] : list) {
      double disc = discountFor(c, biDisc);
      double prob = std::max(static_cast<double>(c) - disc, 0.0) / static_cast<double>(total) +
                    lambda * p1[w1];
      float lp = static_cast<float>(std::log10(std::max(prob, 1e-8)));
      fullBiLog10P.emplace(pack2(static_cast<uint16_t>(w0), w1), lp);

      // Stolcke importance score: c * |logP(w1|w0) - logP(w1)|
      float gain = std::fabs(lp - uniLog10P[w1]);
      float importance = static_cast<float>(c) * gain;
      // Give <BOS> bigrams a slight preservation boost so sentence-start modeling stays sharp
      if (w0 == kBosId) importance *= 1.5f;

      if (c >= 2 || (w0 == kBosId && c >= 2)) {
        allBigrams.push_back(BigramRec{
            static_cast<uint16_t>(w0), w1, c, lp, 0.0f, importance, false});
      }
    }
    list.clear();
    list.shrink_to_fit();
  }
  biByW0.clear();
  std::cerr << "[cflm] Eligible bigrams (c>=2): " << allBigrams.size() << "\n";

  // Keep top maxBigrams by Stolcke importance score
  if (allBigrams.size() > maxBigrams) {
    std::nth_element(allBigrams.begin(), allBigrams.begin() + maxBigrams, allBigrams.end(),
                     [](const BigramRec& a, const BigramRec& b) { return a.score > b.score; });
    allBigrams.resize(maxBigrams);
  }
  std::sort(allBigrams.begin(), allBigrams.end(), [](const BigramRec& a, const BigramRec& b) {
    if (a.w0 != b.w0) return a.w0 < b.w0;
    return a.w1 < b.w1;
  });

  // Build fast lookup for kept bigrams: key -> index in allBigrams
  std::unordered_map<uint64_t, uint32_t> keptBigramIndex;
  keptBigramIndex.reserve(allBigrams.size() * 2);
  for (uint32_t i = 0; i < allBigrams.size(); ++i) {
    keptBigramIndex.emplace(pack2(allBigrams[i].w0, allBigrams[i].w1), i);
  }

  // Recompute exact normalized unigram backoff weights after bigram pruning
  std::vector<float> uniLog10BO(V, 0.0f);
  {
    size_t idx = 0;
    for (size_t w0 = 0; w0 < V; ++w0) {
      double sumKeptBi = 0.0;
      double sumKeptUni = 0.0;
      while (idx < allBigrams.size() && allBigrams[idx].w0 == w0) {
        sumKeptBi += std::pow(10.0, static_cast<double>(allBigrams[idx].log10P));
        sumKeptUni += p1[allBigrams[idx].w1];
        idx++;
      }
      double num = std::max(1.0 - sumKeptBi, 1e-6);
      double den = std::max(1.0 - sumKeptUni, 1e-6);
      double bo = std::clamp(num / den, 1e-4, 20.0);
      uniLog10BO[w0] = static_cast<float>(std::log10(bo));
    }
  }

  // 5. Compute Interpolated Modified Kneser-Ney Trigram probabilities for kept bigram contexts
  std::vector<std::vector<std::pair<uint16_t, uint32_t>>> triByBi(allBigrams.size());
  for (const auto& kv : trigramCounts) {
    uint16_t w0 = static_cast<uint16_t>((kv.first >> 32) & 0xFFFF);
    uint16_t w1 = static_cast<uint16_t>((kv.first >> 16) & 0xFFFF);
    uint16_t w2 = static_cast<uint16_t>(kv.first & 0xFFFF);
    auto it = keptBigramIndex.find(pack2(w0, w1));
    if (it == keptBigramIndex.end()) continue;
    triByBi[it->second].emplace_back(w2, kv.second);
  }
  trigramCounts.clear();
  trigramCounts.rehash(0);

  auto queryBigramProb = [&](uint16_t w1, uint16_t w2) -> double {
    auto it = fullBiLog10P.find(pack2(w1, w2));
    if (it != fullBiLog10P.end()) {
      return std::pow(10.0, static_cast<double>(it->second));
    }
    double bo = std::pow(10.0, static_cast<double>(uniLog10BO[w1]));
    return std::clamp(bo * p1[w2], 1e-8, 0.999999);
  };

  std::vector<TrigramRec> allTrigrams;
  allTrigrams.reserve(maxTrigrams * 2);

  for (size_t biIdx = 0; biIdx < allBigrams.size(); ++biIdx) {
    auto& list = triByBi[biIdx];
    if (list.empty()) continue;
    const uint16_t w0 = allBigrams[biIdx].w0;
    const uint16_t w1 = allBigrams[biIdx].w1;

    uint64_t total = 0;
    uint64_t n1 = 0, n2 = 0, n3p = 0;
    for (const auto& [w2, c] : list) {
      total += c;
      if (c == 1) n1++;
      else if (c == 2) n2++;
      else n3p++;
    }
    double lambda =
        (triDisc.d1 * n1 + triDisc.d2 * n2 + triDisc.d3p * n3p) / static_cast<double>(total);
    lambda = std::clamp(lambda, 1e-5, 0.9999);

    for (const auto& [w2, c] : list) {
      if (c < 2) continue;  // Never keep singleton trigrams
      double pLower = queryBigramProb(w1, w2);
      double disc = discountFor(c, triDisc);
      double prob = std::max(static_cast<double>(c) - disc, 0.0) / static_cast<double>(total) +
                    lambda * pLower;
      float lp = static_cast<float>(std::log10(std::max(prob, 1e-8)));
      float lpLower = static_cast<float>(std::log10(std::max(pLower, 1e-8)));
      float gain = std::fabs(lp - lpLower);
      float importance = static_cast<float>(c) * gain;
      if (w0 == kBosId) importance *= 1.25f;

      allTrigrams.push_back(TrigramRec{w0, w1, w2, c, lp, importance});
    }
    list.clear();
    list.shrink_to_fit();
  }
  triByBi.clear();
  std::cerr << "[cflm] Eligible trigrams (c>=2 on kept contexts): " << allTrigrams.size() << "\n";

  // Prune trigrams to maxTrigrams by Stolcke importance score
  if (allTrigrams.size() > maxTrigrams) {
    std::nth_element(allTrigrams.begin(), allTrigrams.begin() + maxTrigrams, allTrigrams.end(),
                     [](const TrigramRec& a, const TrigramRec& b) { return a.score > b.score; });
    allTrigrams.resize(maxTrigrams);
  }
  std::sort(allTrigrams.begin(), allTrigrams.end(), [](const TrigramRec& a, const TrigramRec& b) {
    if (a.w0 != b.w0) return a.w0 < b.w0;
    if (a.w1 != b.w1) return a.w1 < b.w1;
    return a.w2 < b.w2;
  });

  // Recompute exact normalized bigram backoff weights after trigram pruning
  {
    size_t tIdx = 0;
    for (size_t bIdx = 0; bIdx < allBigrams.size(); ++bIdx) {
      const uint16_t w0 = allBigrams[bIdx].w0;
      const uint16_t w1 = allBigrams[bIdx].w1;
      double sumKeptTri = 0.0;
      double sumKeptLower = 0.0;
      while (tIdx < allTrigrams.size() && allTrigrams[tIdx].w0 == w0 &&
             allTrigrams[tIdx].w1 == w1) {
        sumKeptTri += std::pow(10.0, static_cast<double>(allTrigrams[tIdx].log10P));
        sumKeptLower += queryBigramProb(w1, allTrigrams[tIdx].w2);
        tIdx++;
      }
      if (sumKeptTri == 0.0) {
        allBigrams[bIdx].log10BO = 0.0f;
      } else {
        double num = std::max(1.0 - sumKeptTri, 1e-6);
        double den = std::max(1.0 - sumKeptLower, 1e-6);
        double bo = std::clamp(num / den, 1e-4, 20.0);
        allBigrams[bIdx].log10BO = static_cast<float>(std::log10(bo));
      }
    }
  }

  // 6. Compute quantization bounds
  float probMin = 0.0f, probMax = -10.0f;
  float boMin = 0.0f, boMax = -10.0f;
  auto trackProb = [&](float v) {
    probMin = std::min(probMin, v);
    probMax = std::max(probMax, v);
  };
  auto trackBO = [&](float v) {
    boMin = std::min(boMin, v);
    boMax = std::max(boMax, v);
  };
  for (size_t i = 0; i < V; ++i) {
    trackProb(uniLog10P[i]);
    trackBO(uniLog10BO[i]);
  }
  for (const auto& b : allBigrams) {
    trackProb(b.log10P);
    trackBO(b.log10BO);
  }
  for (const auto& t : allTrigrams) {
    trackProb(t.log10P);
  }
  probMin = std::max(probMin, -8.5f);
  probMax = std::min(probMax, 0.0f);
  boMin = std::max(boMin, -4.5f);
  boMax = std::min(boMax, 1.5f);
  float probScale = (probMax - probMin) / 255.0f;
  float boScale = (boMax - boMin) / 255.0f;

  // 7. Pack string pool & vocab offsets
  std::vector<uint32_t> vocabOffsets;
  vocabOffsets.reserve(V + 1);
  std::string stringPool;
  stringPool.reserve(V * 6);
  std::vector<uint8_t> vocabFlags;
  vocabFlags.reserve(V);
  for (size_t i = 0; i < V; ++i) {
    vocabOffsets.push_back(static_cast<uint32_t>(stringPool.size()));
    stringPool.append(vocab[i].token);
    vocabFlags.push_back(vocab[i].flags);
  }
  vocabOffsets.push_back(static_cast<uint32_t>(stringPool.size()));

  // Build disk unigram table (V + 1 entries with sentinel)
  std::vector<UnigramDisk> uniDisk(V + 1);
  {
    uint32_t bCursor = 0;
    for (size_t w0 = 0; w0 < V; ++w0) {
      uniDisk[w0].bigramStart = bCursor;
      uniDisk[w0].qLogP = quantize(uniLog10P[w0], probMin, probScale);
      uniDisk[w0].qBackoff = quantize(uniLog10BO[w0], boMin, boScale);
      uniDisk[w0].pad = 0;
      while (bCursor < allBigrams.size() && allBigrams[bCursor].w0 == w0) {
        bCursor++;
      }
    }
    uniDisk[V].bigramStart = static_cast<uint32_t>(allBigrams.size());
    uniDisk[V].qLogP = 0;
    uniDisk[V].qBackoff = 0;
    uniDisk[V].pad = 0;
  }

  // Build disk bigram table (N2 + 1 entries with sentinel)
  std::vector<BigramDisk> biDisk(allBigrams.size() + 1);
  {
    uint32_t tCursor = 0;
    for (size_t i = 0; i < allBigrams.size(); ++i) {
      const uint16_t w0 = allBigrams[i].w0;
      const uint16_t w1 = allBigrams[i].w1;
      biDisk[i].trigramStart = tCursor;
      biDisk[i].w1 = w1;
      biDisk[i].qLogP = quantize(allBigrams[i].log10P, probMin, probScale);
      biDisk[i].qBackoff = quantize(allBigrams[i].log10BO, boMin, boScale);
      while (tCursor < allTrigrams.size() && allTrigrams[tCursor].w0 == w0 &&
             allTrigrams[tCursor].w1 == w1) {
        tCursor++;
      }
    }
    biDisk[allBigrams.size()].trigramStart = static_cast<uint32_t>(allTrigrams.size());
    biDisk[allBigrams.size()].w1 = 0;
    biDisk[allBigrams.size()].qLogP = 0;
    biDisk[allBigrams.size()].qBackoff = 0;
  }

  // Build packed 3-byte trigram table
  std::vector<uint8_t> triDisk;
  triDisk.reserve(allTrigrams.size() * 3);
  for (const auto& t : allTrigrams) {
    triDisk.push_back(static_cast<uint8_t>(t.w2 & 0xFF));
    triDisk.push_back(static_cast<uint8_t>((t.w2 >> 8) & 0xFF));
    triDisk.push_back(quantize(t.log10P, probMin, probScale));
  }

  // 8. Write binary file
  CflmHeader header{};
  header.magic[0] = 'C';
  header.magic[1] = 'F';
  header.magic[2] = 'L';
  header.magic[3] = 'M';
  header.version = kCflmVersion;
  header.vocabCount = static_cast<uint32_t>(V);
  header.bigramCount = static_cast<uint32_t>(allBigrams.size());
  header.trigramCount = static_cast<uint32_t>(allTrigrams.size());
  header.stringPoolBytes = static_cast<uint32_t>(stringPool.size());
  header.probMin = probMin;
  header.probScale = probScale;
  header.boMin = boMin;
  header.boScale = boScale;
  header.unkLog10P = unkLog10P;

  std::ofstream out(outPath, std::ios::binary | std::ios::trunc);
  if (!out) {
    std::cerr << "Failed to open output: " << outPath << "\n";
    return 1;
  }
  out.write(reinterpret_cast<const char*>(&header), sizeof(header));
  out.write(reinterpret_cast<const char*>(vocabOffsets.data()),
            static_cast<std::streamsize>(vocabOffsets.size() * sizeof(uint32_t)));
  out.write(reinterpret_cast<const char*>(vocabFlags.data()),
            static_cast<std::streamsize>(vocabFlags.size()));
  writeZeroPad(out, 4);
  out.write(stringPool.data(), static_cast<std::streamsize>(stringPool.size()));
  writeZeroPad(out, 4);
  out.write(reinterpret_cast<const char*>(uniDisk.data()),
            static_cast<std::streamsize>(uniDisk.size() * sizeof(UnigramDisk)));
  out.write(reinterpret_cast<const char*>(biDisk.data()),
            static_cast<std::streamsize>(biDisk.size() * sizeof(BigramDisk)));
  out.write(reinterpret_cast<const char*>(triDisk.data()),
            static_cast<std::streamsize>(triDisk.size()));
  writeZeroPad(out, 4);

  auto finalSize = static_cast<size_t>(out.tellp());
  out.close();

  std::cerr << "[cflm] Wrote " << outPath << " (" << finalSize << " bytes = "
            << (static_cast<double>(finalSize) / (1024.0 * 1024.0)) << " MB)\n"
            << "       vocab=" << V << " bigrams=" << allBigrams.size()
            << " trigrams=" << allTrigrams.size() << "\n"
            << "       prob=[" << probMin << ", " << probMax << "] bo=[" << boMin << ", " << boMax
            << "]\n";
  return 0;
}
