//! 转移分（spec §7.2）：一处定义，束搜索与前缀候选共用。
//! 有语言模型：命中 bigram（句首查 `SSUC`）取其值，否则一元 + 回退惩罚；无模型：一元。
use lingxi_dict::{Dictionary, WordId};
use lingxi_lm::LanguageModel;

/// 词 id 越界（词库损坏）时的一元下限：量化范围是 [-20, 0]，-40 比任何真实值都低。
pub const MISSING_LOGP: f32 = -40.0;

/// 转移的前文：句首查 `SSUC`；前词已知查它的后继行。无语言模型时两者都退化为一元。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Context {
    Start,
    Word(WordId),
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Transition {
    pub unigram: f32,
    pub score: f32,
    pub bigram_hit: bool,
}

pub struct Scorer<'a> {
    dict: &'a Dictionary,
    lm: Option<&'a LanguageModel>,
    backoff_penalty: f32,
}

impl<'a> Scorer<'a> {
    pub fn new(
        dict: &'a Dictionary,
        lm: Option<&'a LanguageModel>,
        backoff_penalty: f32,
    ) -> Scorer<'a> {
        Scorer {
            dict,
            lm,
            backoff_penalty,
        }
    }

    pub fn has_model(&self) -> bool {
        self.lm.is_some()
    }

    pub fn unigram(&self, word: WordId) -> f32 {
        self.dict.logp(word).unwrap_or(MISSING_LOGP)
    }

    pub fn breakdown(&self, ctx: Context, word: WordId) -> Transition {
        let unigram = self.unigram(word);
        let hit = self.lm.and_then(|lm| match ctx {
            Context::Start => lm.start_bigram(word),
            Context::Word(prev) => lm.bigram(prev, word),
        });
        match (self.lm, hit) {
            (None, _) => Transition {
                unigram,
                score: unigram,
                bigram_hit: false,
            },
            (Some(_), Some(score)) => Transition {
                unigram,
                score,
                bigram_hit: true,
            },
            (Some(_), None) => Transition {
                unigram,
                score: unigram + self.backoff_penalty,
                bigram_hit: false,
            },
        }
    }

    pub fn transition(&self, ctx: Context, word: WordId) -> f32 {
        self.breakdown(ctx, word).score
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};

    fn id(dict: &Dictionary, text: &str) -> WordId {
        dict.entries().find(|e| e.text == text).unwrap().id
    }

    #[test]
    fn bigram_hit_start_row_and_backoff() {
        let base = sample_base_with_lm();
        let scorer = Scorer::new(&base.dict, base.lm.as_ref(), -4.0);
        let (wo, xian, xian2) = (
            id(&base.dict, "我"),
            id(&base.dict, "线"),
            id(&base.dict, "先"),
        );
        assert!(scorer.has_model());
        assert!((scorer.transition(Context::Start, wo) + 1.0).abs() < 0.01);
        let hit = scorer.breakdown(Context::Word(wo), xian);
        assert!(hit.bigram_hit && (hit.score + 0.2).abs() < 0.01);
        let miss = scorer.breakdown(Context::Word(wo), xian2);
        assert!(!miss.bigram_hit);
        assert!((miss.score - (scorer.unigram(xian2) - 4.0)).abs() < 1e-6);
        assert!((miss.unigram - base.dict.logp(xian2).unwrap()).abs() < 1e-6);
    }

    #[test]
    fn without_model_transition_is_unigram() {
        let dict = sample_dictionary();
        let scorer = Scorer::new(&dict, None, -4.0);
        let wo = id(&dict, "我");
        assert!(!scorer.has_model());
        assert_eq!(
            scorer.transition(Context::Start, wo),
            dict.logp(wo).unwrap()
        );
        assert_eq!(
            scorer.transition(Context::Word(3), wo),
            dict.logp(wo).unwrap()
        );
    }

    #[test]
    fn missing_word_gets_floor_not_panic() {
        let dict = sample_dictionary();
        let scorer = Scorer::new(&dict, None, -4.0);
        assert_eq!(scorer.unigram(9999), MISSING_LOGP);
        assert_eq!(scorer.transition(Context::Start, 9999), MISSING_LOGP);
    }
}
