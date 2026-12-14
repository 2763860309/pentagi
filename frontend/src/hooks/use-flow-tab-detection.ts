import { useCallback, useMemo, useState } from 'react';
import { useSearchParams } from 'react-router-dom';

const CENTRAL_TAB_VALUES = ['automation', 'assistant', 'dashboard'];

/**
 * Detects the appropriate central tab based on priority:
 * 1. Manual user selection
 * 2. URL search parameter (?tab=...)
 * 3. Default: 'automation'. The first-stage performance split intentionally
 *    avoids loading historical messages just to select an initial tab.
 */
export function useFlowTabDetection() {
    const [searchParams, setSearchParams] = useSearchParams();
    const [manualTab, setManualTab] = useState<null | string>(null);

    const resolvedTab = useMemo(() => {
        if (manualTab) {
            return manualTab;
        }

        const tabParam = searchParams.get('tab');

        if (tabParam && CENTRAL_TAB_VALUES.includes(tabParam)) {
            return tabParam;
        }

        return 'automation';
    }, [manualTab, searchParams]);

    const handleTabChange = useCallback(
        (tab: string) => {
            setManualTab(tab);
            setSearchParams({ tab });
        },
        [setSearchParams],
    );

    return { handleTabChange, resolvedTab };
}
