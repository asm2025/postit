//! A dry run of the parse `ammonia` does, so a raw HTML block built to make that parse slow or
//! large is refused before it runs.
//!
//! The parser is `html5ever`, called the way `ammonia` 4.2 calls it (a fragment in a `div`,
//! default options), with a tree sink that keeps only what the parser asks of it: each node's
//! name, parent, and children, never attribute values or text. The input goes in one character
//! at a time, and feeding stops as soon as a count passes its limit, so the parser never runs
//! far past one. The sink counts:
//!
//! - elements: those the parser creates, the ones it reopens or copies included, plus every
//!   move of an element or comment already in the tree (`ammonia`'s tree pays for each move,
//!   and mending misnested tags can move many children while creating one element);
//! - attribute work: the attributes those elements carry, the attributes `ammonia`'s tree
//!   compares when a stray `<html>` tag adds its own to the root, and the attributes the parser
//!   compares when it adds a formatting element (it checks the new one against each like it
//!   already open, attribute by attribute, to keep at most three);
//! - the most attributes on one element: the tokenizer checks each new attribute name against
//!   the tag's others, so a tag's cost grows with the square of its attributes, paid once here
//!   and refused before `ammonia` pays it again;
//! - the bytes of the attribute values those elements carry: a copy shares its value with the
//!   original, but `ammonia` filters and writes out each copy's;
//! - the depth of each element when it is inserted.

use std::borrow::Cow;
use std::cell::{Cell, RefCell};
use std::rc::{Rc, Weak};

use html5ever::driver::{self, ParseOpts};
use html5ever::interface::{
    Attribute, ElementFlags, ExpandedName, NodeOrText, QuirksMode, TreeSink,
};
use html5ever::tendril::{StrTendril, TendrilSink};
use html5ever::{LocalName, QualName, local_name, ns};

/// How much parsing work a raw HTML block may take.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Limits {
    /// The most elements the parser may create, plus moves of nodes already placed.
    pub elements: usize,
    /// The most attribute work, as the module documentation counts it.
    pub attributes: usize,
    /// The most attributes one element may carry.
    pub element_attributes: usize,
    /// The most bytes of attribute values the elements may carry.
    pub attribute_bytes: usize,
    /// The deepest an element may be when it is inserted; a top-level element is at 1.
    pub depth: usize,
}

/// What a parse did, counted until a limit was passed.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct Work {
    pub elements: usize,
    pub attributes: usize,
    /// The most attributes any one element carried.
    pub widest: usize,
    pub attribute_bytes: usize,
    pub deepest: usize,
}

impl Work {
    /// Whether any count passes its limit.
    pub fn exceeds(&self, limits: &Limits) -> bool {
        self.elements > limits.elements
            || self.attributes > limits.attributes
            || self.widest > limits.element_attributes
            || self.attribute_bytes > limits.attribute_bytes
            || self.deepest > limits.depth
    }
}

/// Parses `input` as `ammonia` does and counts the work, stopping once it exceeds `limits`.
pub(crate) fn parse_work(input: &str, limits: &Limits) -> Work {
    let mut parser = driver::parse_fragment(
        Counter::new(*limits),
        ParseOpts::default(),
        QualName::new(None, ns!(html), local_name!("div")),
        vec![],
        false,
    );
    // The context element and the root `html` element are not the input's.
    parser.tokenizer.sink.sink.work.set(Work::default());
    let mut buffer = [0_u8; 4];
    for c in input.chars() {
        parser.process(StrTendril::from_slice(c.encode_utf8(&mut buffer)));
        let work = parser.tokenizer.sink.sink.work.get();
        if work.exceeds(limits) {
            return work;
        }
    }
    parser.finish()
}

/// The formatting elements: adding one compares it with those like it already open.
const FORMATTING: [LocalName; 14] = [
    local_name!("a"),
    local_name!("b"),
    local_name!("big"),
    local_name!("code"),
    local_name!("em"),
    local_name!("font"),
    local_name!("i"),
    local_name!("nobr"),
    local_name!("s"),
    local_name!("small"),
    local_name!("strike"),
    local_name!("strong"),
    local_name!("tt"),
    local_name!("u"),
];

/// A node as far as the tree builder's decisions go: its name, where it is, and, for a
/// `template`, its contents.
struct Node {
    /// `None` for the document, a template's contents, and a comment.
    name: Option<QualName>,
    /// How many attributes the element carries.
    attributes: Cell<usize>,
    /// Whether the node was ever inserted: a later insertion is a move, and the parser
    /// compares a formatting element with those like it once, before its first insertion.
    placed: Cell<bool>,
    parent: RefCell<Weak<Node>>,
    children: RefCell<Vec<Weak<Node>>>,
    template_contents: Option<Rc<Node>>,
    integration_point: bool,
}

impl Node {
    fn new(name: Option<QualName>) -> Self {
        Self {
            name,
            attributes: Cell::new(0),
            placed: Cell::new(false),
            parent: RefCell::new(Weak::new()),
            children: RefCell::new(Vec::new()),
            template_contents: None,
            integration_point: false,
        }
    }

    fn parent(&self) -> Option<Rc<Node>> {
        self.parent.borrow().upgrade()
    }
}

type Handle = Rc<Node>;

/// The tree sink. It owns every node, and links between nodes are weak, so a deep tree drops
/// without recursion.
struct Counter {
    document: Handle,
    nodes: RefCell<Vec<Handle>>,
    limits: Limits,
    work: Cell<Work>,
}

impl Counter {
    fn new(limits: Limits) -> Self {
        Self {
            document: Rc::new(Node::new(None)),
            nodes: RefCell::new(Vec::new()),
            limits,
            work: Cell::new(Work::default()),
        }
    }

    fn keep(&self, node: Node) -> Handle {
        let node = Rc::new(node);
        self.nodes.borrow_mut().push(Rc::clone(&node));
        node
    }

    fn count(&self, add: impl FnOnce(&mut Work)) {
        let mut work = self.work.get();
        add(&mut work);
        self.work.set(work);
    }

    /// Makes `child` a child of `parent`, taking it from its old parent. The tree builder
    /// never asks about the order of children, so it is not kept.
    fn attach(&self, parent: &Handle, child: &Handle) {
        detach(child);
        *child.parent.borrow_mut() = Rc::downgrade(parent);
        parent.children.borrow_mut().push(Rc::downgrade(child));
        let moved = child.placed.replace(true);
        if moved {
            self.count(|work| work.elements += 1);
        }
        if child.name.is_some() {
            self.inserted(child, !moved);
        }
    }

    /// Walks up from a newly inserted `element` to the root `html` element (a template's
    /// contents lead to the template), at most one step past the depth limit. Counts its depth
    /// and, on a formatting element's first insertion, the attributes compared with each like
    /// it above, which stand for those the parser compared it with: the ones it keeps open.
    fn inserted(&self, element: &Handle, first: bool) {
        let name = element.name.as_ref().map(QualName::expanded);
        let formatting = first
            && name.is_some_and(|name| *name.ns == ns!(html) && FORMATTING.contains(name.local));
        let mut elements = 0;
        let mut compared = 0;
        let mut node = Rc::clone(element);
        // The root `html` element's parent is the document, so it is counted too.
        while elements <= self.limits.depth + 1 {
            let Some(parent) = node.parent() else {
                break;
            };
            if let Some(above) = &node.name {
                elements += 1;
                if formatting && !Rc::ptr_eq(&node, element) && name == Some(above.expanded()) {
                    compared += 1 + element.attributes.get() + node.attributes.get();
                }
            }
            node = parent;
        }
        self.count(|work| {
            work.deepest = work.deepest.max(elements.saturating_sub(1));
            work.attributes += compared;
        });
    }
}

fn value_bytes(attrs: &[Attribute]) -> usize {
    attrs.iter().map(|attribute| attribute.value.len()).sum()
}

/// Takes `node` from its parent's children, if it has a parent.
fn detach(node: &Handle) {
    let Some(parent) = node.parent.replace(Weak::new()).upgrade() else {
        return;
    };
    let mut children = parent.children.borrow_mut();
    if let Some(at) = children
        .iter()
        .rposition(|c| c.as_ptr() == Rc::as_ptr(node))
    {
        children.remove(at);
    }
}

impl TreeSink for Counter {
    type Handle = Handle;
    type Output = Work;
    type ElemName<'a> = ExpandedName<'a>;

    fn finish(self) -> Work {
        self.work.get()
    }

    fn parse_error(&self, _msg: Cow<'static, str>) {}

    fn get_document(&self) -> Handle {
        Rc::clone(&self.document)
    }

    fn elem_name<'a>(&'a self, target: &'a Handle) -> ExpandedName<'a> {
        #[allow(clippy::expect_used)]
        target
            .name
            .as_ref()
            .expect("the tree builder names elements only")
            .expanded()
    }

    fn create_element(&self, name: QualName, attrs: Vec<Attribute>, flags: ElementFlags) -> Handle {
        self.count(|work| {
            work.elements += 1;
            work.attributes += attrs.len();
            work.widest = work.widest.max(attrs.len());
            work.attribute_bytes += value_bytes(&attrs);
        });
        let node = self.keep(Node {
            attributes: Cell::new(attrs.len()),
            template_contents: flags.template.then(|| self.keep(Node::new(None))),
            integration_point: flags.mathml_annotation_xml_integration_point,
            ..Node::new(Some(name))
        });
        if let Some(contents) = &node.template_contents {
            // For depth only: the contents sit inside their template.
            *contents.parent.borrow_mut() = Rc::downgrade(&node);
        }
        node
    }

    fn create_comment(&self, _text: StrTendril) -> Handle {
        self.keep(Node::new(None))
    }

    fn create_pi(&self, _target: StrTendril, _data: StrTendril) -> Handle {
        self.keep(Node::new(None))
    }

    fn append(&self, parent: &Handle, child: NodeOrText<Handle>) {
        if let NodeOrText::AppendNode(child) = child {
            self.attach(parent, &child);
        }
    }

    fn append_based_on_parent_node(
        &self,
        element: &Handle,
        prev_element: &Handle,
        child: NodeOrText<Handle>,
    ) {
        if element.parent().is_some() {
            self.append_before_sibling(element, child);
        } else {
            self.append(prev_element, child);
        }
    }

    fn append_doctype_to_document(
        &self,
        _name: StrTendril,
        _public_id: StrTendril,
        _system_id: StrTendril,
    ) {
    }

    fn get_template_contents(&self, target: &Handle) -> Handle {
        #[allow(clippy::expect_used)]
        Rc::clone(
            target
                .template_contents
                .as_ref()
                .expect("the tree builder asks templates only"),
        )
    }

    fn same_node(&self, x: &Handle, y: &Handle) -> bool {
        Rc::ptr_eq(x, y)
    }

    fn set_quirks_mode(&self, _mode: QuirksMode) {}

    fn append_before_sibling(&self, sibling: &Handle, new_node: NodeOrText<Handle>) {
        if let (NodeOrText::AppendNode(child), Some(parent)) = (new_node, sibling.parent()) {
            self.attach(&parent, &child);
        }
    }

    /// `ammonia`'s tree compares the element's attributes with the new ones on every call.
    fn add_attrs_if_missing(&self, target: &Handle, attrs: Vec<Attribute>) {
        let had = target.attributes.get();
        target.attributes.set(had + attrs.len());
        self.count(|work| {
            work.attributes += had + attrs.len();
            work.widest = work.widest.max(attrs.len());
            work.attribute_bytes += value_bytes(&attrs);
        });
    }

    fn remove_from_parent(&self, target: &Handle) {
        detach(target);
    }

    fn reparent_children(&self, node: &Handle, new_parent: &Handle) {
        let children = std::mem::take(&mut *node.children.borrow_mut());
        for child in children.iter().filter_map(Weak::upgrade) {
            *child.parent.borrow_mut() = Weak::new();
            self.attach(new_parent, &child);
        }
    }

    fn is_mathml_annotation_xml_integration_point(&self, handle: &Handle) -> bool {
        handle.integration_point
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LOOSE: Limits = Limits {
        elements: 1_000,
        attributes: 1_000,
        element_attributes: 100,
        attribute_bytes: 1_000,
        depth: 100,
    };

    fn work(input: &str) -> Work {
        parse_work(input, &LOOSE)
    }

    #[test]
    fn elements_are_counted_as_the_parser_creates_them() {
        assert_eq!(work("").elements, 0);
        assert_eq!(work("<p><b>x</b></p>").elements, 2);
        // Tags in a comment, an attribute, or as text in a `textarea` create nothing.
        assert_eq!(work("<!-- <p><p> --><i title=\"<p><p>\">x</i>").elements, 1);
        assert_eq!(work("<textarea><p><p></textarea>").elements, 1);
        // `b` left open is reopened in the next paragraph.
        assert_eq!(work("<p><b>x</p><p>y").elements, 4);
        // A quoted `>` does not end a tag.
        assert_eq!(work("<p><b title=\">\" id=1></p><p>y").elements, 4);
        // Crossed tags are mended with a copy, and the `p` and its child move.
        assert_eq!(work("<b><p>x</b>y</p>").elements, 3 + 1);
        // Mending moves the block, then each of its children into the copy.
        assert_eq!(work("<b><div><br><br><br></b>").elements, 6 + 1 + 3);
    }

    #[test]
    fn depth_is_counted_where_the_element_lands() {
        assert_eq!(work("<p>x</p><p>y</p>").deepest, 1);
        assert_eq!(work("<div><div><span>x").deepest, 3);
        // A `p` closes the open `p`, so these never nest.
        assert_eq!(work(&"<p>".repeat(50)).deepest, 1);
        // A template's contents sit inside it.
        assert_eq!(work("<template><div><div>").deepest, 3);
        // Foreign content nests as written.
        assert_eq!(work(&format!("<svg>{}", "<g>".repeat(20))).deepest, 21);
    }

    #[test]
    fn attribute_work_counts_copies_and_comparisons() {
        assert_eq!(work("<p a b c>x</p>").attributes, 3);
        // Copied into the second paragraph.
        assert_eq!(work("<p><b a b></p><p>y").attributes, 4);
        // The inner `b` is compared with the outer: one, plus both attribute lists.
        assert_eq!(work("<b a b><b c>x").attributes, 3 + 1 + 3);
        // The root compares its attributes with each stray `html` tag's.
        assert_eq!(work("<html a><html b>").attributes, 1 + 2);
        // A copy carries the original's value bytes again.
        assert_eq!(work("<p><b title=abc></p><p>y").attribute_bytes, 6);
    }

    #[test]
    fn parsing_stops_once_a_limit_is_passed() {
        let limits = Limits {
            elements: 10,
            attributes: 10,
            element_attributes: 10,
            attribute_bytes: 10,
            depth: 10,
        };
        let deep = parse_work(&"<div>".repeat(1_000), &limits);
        assert!(deep.exceeds(&limits));
        assert_eq!(deep.deepest, 11);
        assert_eq!(deep.elements, 11);
        let wide = parse_work(&"<br>".repeat(1_000), &limits);
        assert_eq!(wide.elements, 11);
        let attributes = parse_work(&"<br a>".repeat(1_000), &limits);
        assert_eq!(attributes.attributes, 11);
        let wide = parse_work("<br a b c d e f g h i j k>", &limits);
        assert_eq!(wide.widest, 11);
        assert!(wide.exceeds(&limits));
        let bytes = parse_work(&"<br a=xyzw>".repeat(1_000), &limits);
        assert_eq!(bytes.attribute_bytes, 12);
        assert!(!parse_work(&"<br>".repeat(10), &limits).exceeds(&limits));
    }
}
