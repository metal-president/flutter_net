import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/doctype.dart';

const root = '<svg width="24" height="12"><g/></svg>';

void main() {
  group('withoutInternalSubset keeps', () {
    for (final (name, svg) in const [
      ('an SVG without a DOCTYPE', '<!-- [ ] -->$root'),
      ('a DOCTYPE without an internal subset', '<!DOCTYPE svg>$root'),
      (
        'a [ in the quotes of the external identifier',
        '<!DOCTYPE svg PUBLIC "-//W3C//DTD [SVG] 1.1//EN" \'a[b\'>$root',
      ),
      ('a DOCTYPE that does not end', '$root<!DOCTYPE svg "a[b'),
      ('a [ after the DOCTYPE', '<!DOCTYPE svg> [ <svg id="["/>'),
      ('a [ after a DOCTYPE without a >', '<!DOCTYPE svg<svg id=[>'),
      ('a doctype in lower case', '<!doctype svg []>$root'),
      ('an empty string', ''),
    ]) {
      test(name, () => expect(withoutInternalSubset(svg), svg));
    }
  });

  group('withoutInternalSubset removes', () {
    for (final (name, subset) in const [
      ('nothing', ''),
      ('declarations', '<!ENTITY a "b"><!ATTLIST svg c CDATA #IMPLIED> %d;'),
      ('a ] in a comment', '<!-- ] " \' <? -->'),
      ('a ] in quoted values', '<!ENTITY a "]>\'"><!ENTITY b \']>"\'>'),
      ('a ] in a declaration', '<!ELEMENT a ]>'),
      ('a ] in a processing instruction', '<?a ]> " \' <!-- ?>'),
      ('a DOCTYPE in a comment', '<!-- <!DOCTYPE svg [ ]> -->'),
      ('a quote outside of declarations', '"'),
      ('a comment of the shortest length', '<!---->'),
    ]) {
      test(name, () {
        expect(
          withoutInternalSubset('<!DOCTYPE svg [$subset]>$root'),
          '<!DOCTYPE svg >$root',
        );
        expect(
          withoutInternalSubset(
            '<?xml version="1.0"?>\n'
            '<!DOCTYPE svg PUBLIC "a [" \'b ["\' [$subset]\n>\n$root',
          ),
          '<?xml version="1.0"?>\n'
          '<!DOCTYPE svg PUBLIC "a [" \'b ["\' \n>\n$root',
        );
      });
    }
    test('that of a DOCTYPE after the root element', () {
      expect(
        withoutInternalSubset('$root<!DOCTYPE svg [<!-- ] -->]>'),
        '$root<!DOCTYPE svg >',
      );
    });
    test('that of the second DOCTYPE when the first has none', () {
      expect(
        withoutInternalSubset('<!DOCTYPE svg><!DOCTYPE svg []>$root'),
        '<!DOCTYPE svg><!DOCTYPE svg >$root',
      );
    });
    test('that of a DOCTYPE in a comment', () {
      expect(
        withoutInternalSubset('<!-- <!DOCTYPE svg [ ]> -->$root'),
        '<!-- <!DOCTYPE svg > -->$root',
      );
    });
    test('that of a DOCTYPE in CDATA', () {
      expect(
        withoutInternalSubset('<svg><![CDATA[<!DOCTYPE a [b]>]]></svg>'),
        '<svg><![CDATA[<!DOCTYPE a >]]></svg>',
      );
    });
  });

  group('withoutInternalSubset fails for', () {
    for (final (name, svg) in const [
      ('an internal subset that does not end', '<!DOCTYPE svg [ >$root'),
      ('a comment that does not end', '<!DOCTYPE svg [<!-- ]>$root'),
      ('a comment that ends too early', '<!DOCTYPE svg [<!--> ]>$root'),
      ('an instruction that does not end', '<!DOCTYPE svg [<?a ]>$root'),
      ('a quoted value that does not end', '<!DOCTYPE svg [<!a \'b ]>$root'),
      ('another quote than the first', '<!DOCTYPE svg [<!a "b\' ]>'),
      ('two', '<!DOCTYPE svg [ ]><!DOCTYPE svg [ ]>$root'),
      (
        'one before and one after the root',
        '<!DOCTYPE a []>$root<!DOCTYPE a[]>',
      ),
      ('two in one DOCTYPE', '<!DOCTYPE svg [ ] [ ]>$root'),
      ('one that ends in a comment', '<!-- <!DOCTYPE svg [ -->$root'),
    ]) {
      test(name, () {
        expect(
          () => withoutInternalSubset(svg),
          throwsA(isA<SvgFormatException>()),
        );
      });
    }
  });
}
