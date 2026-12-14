import { LoaderCircle } from 'lucide-react';

import { Button } from '@/components/ui/button';

interface LoadOlderLogsButtonProps {
    hasNextPage: boolean;
    isLoading: boolean;
    onClick: () => void;
}

function LoadOlderLogsButton({ hasNextPage, isLoading, onClick }: LoadOlderLogsButtonProps) {
    if (!hasNextPage) {return null;}

    return (
        <div className="flex shrink-0 justify-center py-2">
            <Button
                disabled={isLoading}
                onClick={onClick}
                size="sm"
                type="button"
                variant="outline"
            >
                {isLoading && <LoaderCircle className="animate-spin" />}
                {isLoading ? 'Loading older logs...' : 'Load older logs'}
            </Button>
        </div>
    );
}

export default LoadOlderLogsButton;
