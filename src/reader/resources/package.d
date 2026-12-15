/// Local book-relative filesystem resolver. No symlinks or URL schemes.
module reader.resources;
public import reader.resources.path : maxLocalPathBytes, decodeLocalPath;
public import reader.resources.file : ResourceFile, ResourceBytes,
	ResourceStatus, ResourceIdentity, sameResource, maxLocalResourceBytes;
public import reader.resources.book : BookResources;
