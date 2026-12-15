// Stable public navigation API.
module reader.navigation;

public import reader.navigation.position : Position, PagePlan,
	maxPositionOffset, validPosition, clampPosition, stepSection, pageStep;
public import reader.navigation.persistence : PositionLoadResult,
	makePositionPath, loadPosition, savePosition;
