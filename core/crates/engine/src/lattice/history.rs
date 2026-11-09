use super::arcs::Arc;
use super::beam::{Node, PartialPath};
use crate::lexicon::Lexicon;

type RawSignature = (usize, usize, Vec<u8>);
type OutputSignature = (usize, usize, Vec<u8>, String, Vec<u16>, Vec<RawSignature>);

/// Return whether two paths produce the same observable output.
///
/// Word IDs and segmentation boundaries are storage details, not output
/// identities. Compare the whole rendered text and canonical reading while
/// retaining the covered input span so unrelated paths are not collapsed.
pub(super) fn same_output(
    a: &PartialPath,
    b: &PartialPath,
    nodes: &[Node],
    lexicon: &Lexicon<'_>,
    keys: &[u8],
) -> bool {
    path_signature(a, nodes, lexicon, keys) == path_signature(b, nodes, lexicon, keys)
}

fn collect_arcs<'a>(path: &'a PartialPath, nodes: &'a [Node]) -> Vec<&'a Arc> {
    let mut arcs = Vec::new();
    let mut current = Some(path);
    while let Some(path) = current {
        if let Some(arc) = path.arc.as_ref() {
            arcs.push(arc);
        }
        current = path
            .back
            .and_then(|(node, index)| nodes.get(node).and_then(|node| node.paths.get(index)));
    }
    arcs.reverse();
    arcs
}

fn path_signature(
    path: &PartialPath,
    nodes: &[Node],
    lexicon: &Lexicon<'_>,
    keys: &[u8],
) -> Option<OutputSignature> {
    let arcs = collect_arcs(path, nodes);
    let first = arcs.first()?;
    let last = arcs.last()?;
    let start = first.start;
    let end = last.end;
    let covered_keys = keys.get(start..end)?.to_vec();
    let mut text = String::new();
    let mut reading = Vec::new();
    let mut raw = Vec::new();
    for arc in &arcs {
        if let Some(word) = arc.word {
            text.push_str(lexicon.text(word)?);
            reading.extend(lexicon.key_of(word)?);
        } else {
            let bytes = keys.get(arc.start..arc.end)?.to_vec();
            text.push_str(&String::from_utf8_lossy(&bytes));
            raw.push((arc.start, arc.end, bytes));
        }
    }
    Some((start, end, covered_keys, text, reading, raw))
}
