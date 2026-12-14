import { describe, expect, it } from 'vitest';

import { translateUiText } from './ui-zh';

describe('translateUiText', () => {
    it('translates exact UI labels and preserves whitespace', () => {
        expect(translateUiText('  Load older logs  ')).toBe('  加载更早记录  ');
    });

    it('translates supported dynamic labels', () => {
        expect(translateUiText('Flow #42')).toBe('流程 #42');
        expect(translateUiText('3 subtasks')).toBe('3 个子任务');
    });

    it('leaves technical and unknown text unchanged', () => {
        expect(translateUiText('nmap -sV 127.0.0.1')).toBe('nmap -sV 127.0.0.1');
    });
});
