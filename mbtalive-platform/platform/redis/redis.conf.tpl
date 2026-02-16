requirepass ${password}

# Cache-only instance - no persistence. Backs delay-detector's shared schedule
# cache (see services/delay-detector/internal/schedule); a lost dataset is
# repopulated on the next scheduled refresh. Nothing here needs to survive a
# restart, so there's no PVC for this Deployment either.
save ""
appendonly no
