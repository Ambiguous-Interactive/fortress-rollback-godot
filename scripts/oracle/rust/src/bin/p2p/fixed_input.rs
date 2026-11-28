use serde::de::{Error, SeqAccess, Visitor};
use serde::ser::SerializeTuple;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::fmt;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct FixedInput<const N: usize>(pub [u8; N]);

impl<const N: usize> Default for FixedInput<N> {
    fn default() -> Self {
        Self([0; N])
    }
}

// The source's fixed-int codec emits tuples with no vector length prefix.
impl<const N: usize> Serialize for FixedInput<N> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut tuple = serializer.serialize_tuple(N)?;
        for byte in self.0 {
            tuple.serialize_element(&byte)?;
        }
        tuple.end()
    }
}

impl<'de, const N: usize> Deserialize<'de> for FixedInput<N> {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct FixedBytes<const WIDTH: usize>;
        impl<'de, const WIDTH: usize> Visitor<'de> for FixedBytes<WIDTH> {
            type Value = FixedInput<WIDTH>;

            fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                write!(formatter, "{WIDTH} input bytes")
            }

            fn visit_seq<A: SeqAccess<'de>>(self, mut bytes: A) -> Result<Self::Value, A::Error> {
                let mut input = FixedInput::default();
                for (index, byte) in input.0.iter_mut().enumerate() {
                    *byte = bytes.next_element()?.ok_or_else(|| Error::invalid_length(index, &self))?;
                }
                Ok(input)
            }
        }
        deserializer.deserialize_tuple(N, FixedBytes::<N>)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use fortress_rollback::network::codec;

    // Value: protects=exact source input bytes; fails_when=prefix or tail differs; why_new=width 64 exceeds serde array support; seam=source codec
    #[test]
    fn fixed_input_uses_the_pinned_source_encoding() {
        fn check<const N: usize>() {
            let bytes = std::array::from_fn(|index| (index * 37 + 17) as u8);
            let input = FixedInput::<N>(bytes);
            let encoded = codec::encode(&input).unwrap();
            assert_eq!(encoded, bytes);
            assert_eq!(codec::decode::<FixedInput<N>>(&encoded).unwrap(), (input, N));
            assert!(codec::decode::<FixedInput<N>>(&encoded[..N - 1]).is_err());
            assert_eq!(codec::encode(&FixedInput::<N>::default()).unwrap(), [0; N]);
        }

        check::<1>();
        check::<4>();
        check::<32>();
        check::<64>();
    }
}
