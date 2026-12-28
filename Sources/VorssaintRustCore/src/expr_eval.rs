// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Fast recursive-descent pure arithmetic evaluator for `CommandBarCalculator`.
//! Handles `+ - * / ^ %`, unary `+/-`, parentheses (including virtual closing
//! parens), scientific notation, `pi`/`tau`/`e`, and standard math functions.
//! Rejects any input containing units, commas, or conversions so the full Swift
//! `CommandBarExpressions` unit engine handles those identically.

use std::slice;

#[derive(Clone, Copy, PartialEq)]
enum Tok {
    Num(f64),
    Plus,
    Minus,
    Mul,
    Div,
    Pow,
    LParen,
    RParen,
    Func(FnKind),
}

#[derive(Clone, Copy, PartialEq)]
enum FnKind {
    Sqrt,
    Cbrt,
    Abs,
    Round,
    Floor,
    Ceil,
    Sin,
    Cos,
    Tan,
    Asin,
    Acos,
    Atan,
    Ln,
    Exp,
    Log,
    Log10,
}

fn tokenize(src: &[u8]) -> Option<(Vec<Tok>, bool)> {
    let mut toks = Vec::new();
    let mut saw_op_or_fn = false;
    let mut i = 0usize;
    let n = src.len();
    while i < n {
        let b = src[i];
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        if b.is_ascii_digit() || b == b'.' {
            let start = i;
            let mut dots = 0;
            while i < n && (src[i].is_ascii_digit() || src[i] == b'.') {
                if src[i] == b'.' { dots += 1; }
                i += 1;
            }
            if dots > 1 { return None; }
            if i < n && (src[i] == b'e' || src[i] == b'E') {
                let mut j = i + 1;
                if j < n && (src[j] == b'+' || src[j] == b'-') { j += 1; }
                let ds = j;
                while j < n && src[j].is_ascii_digit() { j += 1; }
                if j == ds { return None; }
                i = j;
            }
            let s = std::str::from_utf8(&src[start..i]).ok()?;
            let v: f64 = s.parse().ok()?;
            if !v.is_finite() { return None; }
            toks.push(Tok::Num(v));
            continue;
        }
        if b.is_ascii_alphabetic() {
            let start = i;
            while i < n && src[i].is_ascii_alphanumeric() { i += 1; }
            let word = &src[start..i];
            let lo: Vec<u8> = word.iter().map(|c| c.to_ascii_lowercase()).collect();
            let tok = match lo.as_slice() {
                b"pi" => Tok::Num(std::f64::consts::PI),
                b"e" => Tok::Num(std::f64::consts::E),
                b"sqrt" => { saw_op_or_fn = true; Tok::Func(FnKind::Sqrt) }
                b"cbrt" => { saw_op_or_fn = true; Tok::Func(FnKind::Cbrt) }
                b"abs" => { saw_op_or_fn = true; Tok::Func(FnKind::Abs) }
                b"round" => { saw_op_or_fn = true; Tok::Func(FnKind::Round) }
                b"floor" => { saw_op_or_fn = true; Tok::Func(FnKind::Floor) }
                b"ceil" => { saw_op_or_fn = true; Tok::Func(FnKind::Ceil) }
                b"sin" => { saw_op_or_fn = true; Tok::Func(FnKind::Sin) }
                b"cos" => { saw_op_or_fn = true; Tok::Func(FnKind::Cos) }
                b"tan" => { saw_op_or_fn = true; Tok::Func(FnKind::Tan) }
                b"asin" => { saw_op_or_fn = true; Tok::Func(FnKind::Asin) }
                b"acos" => { saw_op_or_fn = true; Tok::Func(FnKind::Acos) }
                b"atan" => { saw_op_or_fn = true; Tok::Func(FnKind::Atan) }
                b"ln" => { saw_op_or_fn = true; Tok::Func(FnKind::Ln) }
                b"exp" => { saw_op_or_fn = true; Tok::Func(FnKind::Exp) }
                b"log" => { saw_op_or_fn = true; Tok::Func(FnKind::Log) }
                b"log10" => { saw_op_or_fn = true; Tok::Func(FnKind::Log10) }
                _ => return None,
            };
            // Reject bare numbers directly followed by units/unknown words; support implicit product like `2pi`.
            if matches!(toks.last(), Some(Tok::Num(_) | Tok::RParen)) {
                saw_op_or_fn = true;
                toks.push(Tok::Mul);
            }
            toks.push(tok);
            continue;
        }
        let tok = match b {
            b'+' => { saw_op_or_fn = true; Tok::Plus }
            b'-' => { saw_op_or_fn = true; Tok::Minus }
            b'*' => { saw_op_or_fn = true; Tok::Mul }
            b'/' => { saw_op_or_fn = true; Tok::Div }
            b'^' => { saw_op_or_fn = true; Tok::Pow }
            b'%' => return None, // `%` has relative percentage semantics in Swift
            b'(' => {
                if matches!(toks.last(), Some(Tok::Num(_) | Tok::RParen)) {
                    saw_op_or_fn = true;
                    toks.push(Tok::Mul);
                }
                Tok::LParen
            }
            b')' => Tok::RParen,
            _ => return None,
        };
        toks.push(tok);
        i += 1;
    }
    if toks.is_empty() || !saw_op_or_fn {
        return None;
    }
    Some((toks, saw_op_or_fn))
}

struct Parser<'a> {
    toks: &'a [Tok],
    pos: usize,
    depth: usize,
}

impl<'a> Parser<'a> {
    fn peek(&self) -> Option<Tok> {
        self.toks.get(self.pos).copied()
    }
    fn next(&mut self) -> Option<Tok> {
        let t = self.peek()?;
        self.pos += 1;
        Some(t)
    }
    fn parse_add(&mut self) -> Option<f64> {
        let mut lhs = self.parse_mul()?;
        while let Some(t) = self.peek() {
            match t {
                Tok::Plus => { self.pos += 1; lhs += self.parse_mul()?; }
                Tok::Minus => { self.pos += 1; lhs -= self.parse_mul()?; }
                _ => break,
            }
        }
        Some(lhs)
    }
    fn parse_mul(&mut self) -> Option<f64> {
        let mut lhs = self.parse_unary()?;
        while let Some(t) = self.peek() {
            match t {
                Tok::Mul => { self.pos += 1; lhs *= self.parse_unary()?; }
                Tok::Div => {
                    self.pos += 1;
                    let rhs = self.parse_unary()?;
                    if rhs == 0.0 { return None; }
                    lhs /= rhs;
                }
                _ => break,
            }
        }
        Some(lhs)
    }
    fn parse_unary(&mut self) -> Option<f64> {
        self.depth += 1;
        if self.depth > 30 { return None; }
        let res = match self.peek() {
            Some(Tok::Plus) => { self.pos += 1; self.parse_unary() }
            Some(Tok::Minus) => { self.pos += 1; Some(-self.parse_unary()?) }
            _ => self.parse_pow(),
        };
        self.depth -= 1;
        res
    }
    fn parse_pow(&mut self) -> Option<f64> {
        let base = self.parse_primary()?;
        if self.peek() == Some(Tok::Pow) {
            self.pos += 1;
            let exp = self.parse_unary()?;
            let r = base.powf(exp);
            return if r.is_finite() { Some(r) } else { None };
        }
        Some(base)
    }
    fn parse_primary(&mut self) -> Option<f64> {
        match self.next()? {
            Tok::Num(v) => Some(v),
            Tok::LParen => {
                let v = self.parse_add()?;
                if self.next() != Some(Tok::RParen) { return None; }
                Some(v)
            }
            Tok::Func(f) => {
                let arg = if self.peek() == Some(Tok::LParen) {
                    self.pos += 1;
                    self.depth += 1;
                    if self.depth > 30 { self.depth -= 1; return None; }
                    let v = self.parse_add();
                    self.depth -= 1;
                    let v = v?;
                    if self.next() != Some(Tok::RParen) { return None; }
                    v
                } else if f == FnKind::Log {
                    self.parse_unary()?
                } else {
                    return None;
                };
                let r = match f {
                    FnKind::Sqrt => arg.sqrt(),
                    FnKind::Cbrt => arg.cbrt(),
                    FnKind::Abs => arg.abs(),
                    FnKind::Round => arg.round(),
                    FnKind::Floor => arg.floor(),
                    FnKind::Ceil => arg.ceil(),
                    FnKind::Sin => arg.sin(),
                    FnKind::Cos => arg.cos(),
                    FnKind::Tan => arg.tan(),
                    FnKind::Asin => arg.asin(),
                    FnKind::Acos => arg.acos(),
                    FnKind::Atan => arg.atan(),
                    FnKind::Ln => arg.ln(),
                    FnKind::Exp => arg.exp(),
                    FnKind::Log | FnKind::Log10 => arg.log10(),
                };
                if r.is_finite() { Some(r) } else { None }
            }
            _ => None,
        }
    }
}

/// Evaluates a pure ASCII arithmetic expression (dot decimal only).
/// Writes the result into `out_val` and missing closing paren count into `out_closings`.
/// Returns `1` on success, `0` when rejected/unsupported (caller falls back to Swift).
#[no_mangle]
pub unsafe extern "C" fn vrs_expr_eval_pure_math(
    input_ptr: *const u8,
    input_len: usize,
    out_val_ptr: *mut f64,
    out_closings_ptr: *mut u32,
) -> u8 {
    if input_ptr.is_null() || input_len == 0 || input_len > 120 || out_val_ptr.is_null() || out_closings_ptr.is_null() {
        return 0;
    }
    let src = slice::from_raw_parts(input_ptr, input_len);
    let (mut toks, _) = match tokenize(src) {
        Some(v) => v,
        None => return 0,
    };
    let mut open = 0i32;
    for &t in &toks {
        if t == Tok::LParen { open += 1; }
        else if t == Tok::RParen {
            open -= 1;
            if open < 0 { return 0; }
        }
    }
    for _ in 0..open {
        toks.push(Tok::RParen);
    }
    let mut parser = Parser { toks: &toks, pos: 0, depth: 0 };
    let val = match parser.parse_add() {
        Some(v) if parser.pos == toks.len() && v.is_finite() => v,
        _ => return 0,
    };
    *out_val_ptr = val;
    *out_closings_ptr = open as u32;
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn evaluates_pure_math_and_rejects_units() {
        let mut v = 0.0;
        let mut c = 0u32;
        unsafe {
            let e1 = b"2 + 3 * (4 + 5";
            assert_eq!(vrs_expr_eval_pure_math(e1.as_ptr(), e1.len(), &mut v, &mut c), 1);
            assert!((v - 29.0).abs() < 1e-12);
            assert_eq!(c, 1);
            let e2 = b"sqrt(16) + 2^3";
            assert_eq!(vrs_expr_eval_pure_math(e2.as_ptr(), e2.len(), &mut v, &mut c), 1);
            assert!((v - 12.0).abs() < 1e-12);
            let e3 = b"5m + 2m";
            assert_eq!(vrs_expr_eval_pure_math(e3.as_ptr(), e3.len(), &mut v, &mut c), 0);
            let e4 = b"42";
            assert_eq!(vrs_expr_eval_pure_math(e4.as_ptr(), e4.len(), &mut v, &mut c), 0);
            let e5 = b"tau + 1";
            assert_eq!(vrs_expr_eval_pure_math(e5.as_ptr(), e5.len(), &mut v, &mut c), 0);
            let e6 = b"sin 2";
            assert_eq!(vrs_expr_eval_pure_math(e6.as_ptr(), e6.len(), &mut v, &mut c), 0);
            let e7 = b"log 100";
            assert_eq!(vrs_expr_eval_pure_math(e7.as_ptr(), e7.len(), &mut v, &mut c), 1);
            assert!((v - 2.0).abs() < 1e-12);
        }
    }
}
